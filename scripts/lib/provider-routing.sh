#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════════
# lib/provider-routing.sh — Provider routing, config migration, lockout protocol
# Extracted from orchestrate.sh in v9.7.5
# ═══════════════════════════════════════════════════════════════════════════════
# Functions:
#   build_provider_env, resolve_provider_env, migrate_provider_config,
#   set_provider_model, reset_provider_model, is_api_based_provider,
#   lock_provider, is_provider_locked, get_alternate_provider,
#   reset_provider_lockouts, append_provider_history, read_provider_history,
#   build_provider_context
# ═══════════════════════════════════════════════════════════════════════════════

_provider_registry_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
_octo_provider_routing_load_error() {
    if declare -f log >/dev/null 2>&1; then
        log ERROR "$1"
    else
        printf '%s\n' "$1" >&2
    fi
}
source "${_provider_registry_dir}/provider-registry.sh" || { _octo_provider_routing_load_error "provider-routing: failed to load provider-registry.sh"; return 1 2>/dev/null || exit 1; }
source "${_provider_registry_dir}/kimi-env.sh" || { _octo_provider_routing_load_error "provider-routing: failed to load kimi-env.sh"; return 1 2>/dev/null || exit 1; }

# Providers accepted by set_provider_model / reset_provider_model.
#
# Single source of truth. This used to be four hand-maintained copies (two
# matchers plus two user-facing messages) and they had drifted: the reset error
# message omitted openai-compatible and openai-tools even though the matcher
# accepted them. Add a provider here and every site follows.
OCTO_MODEL_CONFIG_PROVIDERS="$(octo_provider_ids model-config)"

octo_model_config_provider_valid() {
    case " ${OCTO_MODEL_CONFIG_PROVIDERS} " in
        *" ${1:-} "*) return 0 ;;
    esac
    return 1
}

octo_model_config_provider_list() {
    printf '%s' "${OCTO_MODEL_CONFIG_PROVIDERS// /, }"
}

_provider_routing_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if ! declare -f octo_model_cache_file >/dev/null 2>&1; then
    source "${_provider_routing_lib_dir}/model-cache-path.sh" 2>/dev/null || true
fi
if ! declare -f octo_model_automatic_target_allowed >/dev/null 2>&1; then
    source "${_provider_routing_lib_dir}/models.sh" || { _octo_provider_routing_load_error "provider-routing: failed to load models.sh"; return 1 2>/dev/null || exit 1; }
fi

# [EXTRACTED to lib/persona-loader.sh] select_opus_mode()

# Agent configurations
# Models (Mar 2026) - Premium defaults for Design Thinking workflows:
# - OpenAI: gpt-6.2-sol (frontier), gpt-6.1-terra (balanced), gpt-5.6-luna (budget),
# [EXTRACTED to lib/dispatch.sh in v9.7.7]

# NOTE: get_agent_command_array() removed in v9.7.7 — was dead code with broken
# `-m` flag (#183). Use get_agent_command() which uses the correct `--model` flag.

# ═══════════════════════════════════════════════════════════════════════════════
# SECURITY: Environment isolation for external CLI providers (v8.7.0)
# Populates PROVIDER_ENV_ARRAY with argv tokens that limit environment
# variables to essentials only. This stays safe when PATH contains spaces.
# ═══════════════════════════════════════════════════════════════════════════════
# `env -i` wipes WORKSPACE_DIR, and two shims that run under it mark a provider
# quota/auth-dead: provider adapters report terminal quota and auth failures
# `Individual quota reached`. `octo_quota_dead_file` derives its path from
# WORKSPACE_DIR with a `$HOME/.claude-octopus` fallback, so under `env -i` the
# shim writes the marker to the fallback while orchestrate.sh and
# check-providers.sh read it under `$CLAUDE_PLUGIN_DATA` (set by Claude Code
# v2.1.78+). The mark lands where nobody reads it: the provider keeps
# advertising `available`, is reseated every session, and the user is prompted
# for a retired provider's keychain entry every single run.
#
# Applied as a wrapper rather than per-arm because several arms `return 0` from
# inside the case and would skip a tail hook, and because a per-call-site fix is
# exactly what let the quota downgrade cover four of thirteen providers before
# it moved into `provider_status`.
_octo_provider_env_append_once() {
    local name="$1" value="$2" entry
    for entry in "${PROVIDER_ENV_ARRAY[@]}"; do
        [[ "$entry" == "${name}="* ]] && return 0
    done
    PROVIDER_ENV_ARRAY+=("${name}=${value}")
}

_octo_provider_env_forward_workspace_dir() {
    [[ ${#PROVIDER_ENV_ARRAY[@]} -gt 0 ]] || return 0
    [[ "${PROVIDER_ENV_ARRAY[0]}" == "env" ]] || return 0
    _octo_provider_env_append_once WORKSPACE_DIR "${WORKSPACE_DIR:-$HOME/.claude-octopus}"
}

_octo_build_openai_tool_loop_env() {
    local requested_provider="${1:-}"
    local credential_env="${2:-}"

    if [[ -z "$credential_env" && "$requested_provider" == "openai-compatible-agent" ]]; then
        if declare -f octopus_provider_definition_field >/dev/null 2>&1; then
            credential_env="$(octopus_provider_definition_field "openai-compatible-agent" api_key_env 2>/dev/null || true)"
        fi
        [[ -n "$credential_env" ]] || credential_env="${OPENAI_COMPAT_API_KEY_ENV:-OPENAI_API_KEY}"
    fi

    # The selected key name can come from providers.json. Never use it for
    # indirect expansion until it has passed the same identifier contract as
    # dispatch-time configuration validation.
    if [[ "$credential_env" == KEENABLE_API_KEY ]]; then
        _octo_provider_routing_load_error 'The search credential cannot authenticate a model provider.'
        PROVIDER_ENV_ARRAY=(false)
        return 1
    fi
    if [[ ! "$credential_env" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        PROVIDER_ENV_ARRAY=(env -i "PATH=$PATH" "HOME=$HOME" "TERM=${TERM:-dumb}" "TMPDIR=${TMPDIR:-/tmp}")
        return 0
    fi

    if [[ -z "${!credential_env:-}" ]] && declare -f resolve_provider_env >/dev/null 2>&1; then
        resolve_provider_env "$credential_env" 2>/dev/null || true
    fi

    PROVIDER_ENV_ARRAY=(env -i "PATH=$PATH" "HOME=$HOME" "TERM=${TERM:-dumb}" "TMPDIR=${TMPDIR:-/tmp}")
    [[ -n "${!credential_env:-}" ]] && PROVIDER_ENV_ARRAY+=("${credential_env}=${!credential_env}")

    # These values alter only the bundled helper's bounded execution contract.
    # Ambient provider keys and unrelated process state remain outside the
    # model-controlled tool loop.
    local _runtime_var
    for _runtime_var in \
        OPENAI_COMPAT_MAX_TOKENS \
        OPENAI_COMPAT_REQUEST_TIMEOUT \
        OPENAI_COMPAT_MAX_RETRIES \
        OPENAI_COMPAT_COMMAND_TIMEOUT \
        OPENAI_COMPAT_UNSAFE_COMMANDS \
        PYTHONIOENCODING \
        LANG \
        LC_ALL; do
        if [[ -n "${!_runtime_var:-}" ]]; then
            PROVIDER_ENV_ARRAY+=("${_runtime_var}=${!_runtime_var}")
        fi
    done
}

# Preserve the workflow-local automatic-peer guard across providers that use
# `env -i` or `env -u`. Without this, a provider subprocess can re-enter the
# automatic router and create a second peer for the same workflow. These are
# internal control values, not credentials, and are forwarded only when the
# caller has set them.
_octo_provider_env_forward_auto_peer_guard() {
    local guard_var
    [[ ${#PROVIDER_ENV_ARRAY[@]} -gt 0 ]] || return 0
    for guard_var in OCTOPUS_AUTO_PEER_ACTIVE OCTOPUS_AUTO_PEER_CHECKED OCTOPUS_AUTO_PEER_RUN_ID; do
        if [[ -n "${!guard_var+x}" ]]; then
            _octo_provider_env_append_once "$guard_var" "${!guard_var}"
        fi
    done
}

# Preserve the council re-entrancy guard across providers that use `env -i`.
# Without this, a seat dispatched under a non-Claude host — whose governed
# worktree memory (CLAUDE-OCTO.md) mandates /octo:council for its review gates —
# re-invokes `orchestrate.sh council` and recurses (#2718). The claude seat runs
# under `env -u` and inherits it, but codex/agy/etc. run under `env -i`, which
# would strip it. Internal control value, not a credential; forwarded only when set.
_octo_provider_env_forward_council_guard() {
    [[ ${#PROVIDER_ENV_ARRAY[@]} -gt 0 ]] || return 0
    [[ "${PROVIDER_ENV_ARRAY[0]}" == "env" ]] || return 0
    [[ -n "${OCTOPUS_COUNCIL_ACTIVE+x}" ]] || return 0
    _octo_provider_env_append_once OCTOPUS_COUNCIL_ACTIVE "$OCTOPUS_COUNCIL_ACTIVE"
}

_octo_run_model_without_search_key() (
    unset KEENABLE_API_KEY || return 1
    "$@"
)

_octo_run_model_without_mistral_key() (
    unset MISTRAL_API_KEY || return 1
    "$@"
)

_octo_run_model_without_earned_skills_nonce() (
    unset OCTOPUS_EARNED_SKILLS_NONCE || return 1
    "$@"
)

# Master list of provider and webhook credential environment variables that
# inheriting CLI providers must not receive unless explicitly owned by that
# provider. Kept Bash 3.2 compatible (indexed array, no declare -A / namerefs).
_octo_unset_foreign_provider_creds() {
    local -a _all_creds=(
        OPENAI_API_KEY
        ANTHROPIC_API_KEY
        ANTHROPIC_AUTH_TOKEN
        CLAUDE_SDK_API_KEY
        AGY_AUTH_TOKEN
        ANTIGRAVITY_API_KEY
        GOOGLE_API_KEY
        GEMINI_API_KEY
        VERTEXAI_API_KEY
        XAI_API_KEY
        CURSOR_API_KEY
        OPENROUTER_API_KEY
        PERPLEXITY_API_KEY
        ORCAROUTER_API_KEY
        LITELLM_API_KEY
        MISTRAL_API_KEY
        KEENABLE_API_KEY
        KIMI_API_KEY
        MOONSHOT_API_KEY
        DEEPSEEK_API_KEY
        ZHIPU_API_KEY
        GLM_API_KEY
        ATLASCLOUD_API_KEY
        CHEAPER_INFERENCE_API_KEY
        CHEAPERINFERENCE_API_KEY
        UBERLLM_API_KEY
        MARTLLM_API_KEY
        API_ROUTE_API_KEY
        COMMAND_CODE_API_KEY
        OPENAI_COMPAT_API_KEY
        QWEN_API_KEY
        COPILOT_GITHUB_TOKEN
        GH_TOKEN
        GITHUB_TOKEN
        CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN
        OCTOPUS_WEBHOOK_TOKEN
        OCTOPUS_EARNED_SKILLS_NONCE
    )
    local _cred _keep _retain
    if [[ ${#PROVIDER_ENV_ARRAY[@]} -eq 0 ]]; then
        PROVIDER_ENV_ARRAY=(env)
    fi
    for _cred in "${_all_creds[@]}"; do
        _retain=false
        for _keep in "$@"; do
            if [[ "$_cred" == "$_keep" ]]; then
                _retain=true
                break
            fi
        done
        if [[ "$_retain" != true ]]; then
            PROVIDER_ENV_ARRAY+=(-u "$_cred")
        fi
    done
}

_octo_provider_env_forward_agy_role() {
    local _req="${1:-}" _role="${2:-}" _canon _eff_role entry
    _canon="$(octo_provider_canonical "${_req%%:*}" 2>/dev/null || printf '%s' "${_req%%:*}")"
    case "$_canon" in
        agy*|antigravity|gemini*) ;;
        *) return 0 ;;
    esac
    _eff_role="${OCTOPUS_AGY_ROLE:-}"
    if [[ -z "$_eff_role" && -n "$_role" && "$_role" != "none" ]]; then
        _eff_role="$_role"
    fi
    [[ -n "$_eff_role" ]] || return 0
    for entry in ${PROVIDER_ENV_ARRAY[@]+"${PROVIDER_ENV_ARRAY[@]}"}; do
        [[ "$entry" == OCTOPUS_AGY_ROLE=* ]] && return 0
    done
    if [[ ${#PROVIDER_ENV_ARRAY[@]} -eq 0 ]]; then
        PROVIDER_ENV_ARRAY=(env "OCTOPUS_AGY_ROLE=${_eff_role}")
    else
        PROVIDER_ENV_ARRAY+=("OCTOPUS_AGY_ROLE=${_eff_role}")
    fi
}

build_provider_env() {
    local _rc=0
    _octo_build_provider_env_impl "$@" || _rc=$?
    if [[ "$_rc" -ne 0 ]]; then
        PROVIDER_ENV_ARRAY=(false)
        return "$_rc"
    fi
    [[ "${PROVIDER_ENV_ARRAY[0]:-}" != false ]] || return 1
    _octo_provider_env_forward_workspace_dir
    _octo_provider_env_forward_auto_peer_guard
    _octo_provider_env_forward_council_guard
    _octo_provider_env_forward_agy_role "${1:-}" "${3:-}"
    # Search uses its own credential in the parent, never in a model child.
    # Some CLI routes inherit the environment rather than using env -i.
    local entry
    for entry in ${PROVIDER_ENV_ARRAY[@]+"${PROVIDER_ENV_ARRAY[@]}"}; do
        if [[ "$entry" == KEENABLE_API_KEY=* ]]; then
            _octo_provider_routing_load_error 'The search credential cannot authenticate a model provider.'
            PROVIDER_ENV_ARRAY=(false)
            return 1
        fi
    done
    if [[ -n "${KEENABLE_API_KEY+x}" ]]; then
        local search_provider="${1:-}"
        search_provider="$(octo_provider_canonical "${search_provider%%:*}" 2>/dev/null || printf '%s' "${search_provider%%:*}")"
        if [[ "${PROVIDER_ENV_ARRAY[0]:-}" == env ]]; then
            PROVIDER_ENV_ARRAY=(env -u KEENABLE_API_KEY "${PROVIDER_ENV_ARRAY[@]:1}")
        elif [[ "$search_provider" == perplexity* || "$search_provider" == openrouter* || "$search_provider" == orcarouter* ]]; then
            # These providers execute shell functions in the current shell.
            PROVIDER_ENV_ARRAY=(_octo_run_model_without_search_key ${PROVIDER_ENV_ARRAY[@]+"${PROVIDER_ENV_ARRAY[@]}"})
        else
            # Binary routes must stay executable after an external launcher
            # such as Tangle's bwrap. env also interprets model assignments.
            PROVIDER_ENV_ARRAY=(env -u KEENABLE_API_KEY ${PROVIDER_ENV_ARRAY[@]+"${PROVIDER_ENV_ARRAY[@]}"})
        fi
    fi
    # The session-stable earned-skills prompt fence nonce is an internal parent
    # secret and must never cross into any child provider environment.
    if [[ -n "${OCTOPUS_EARNED_SKILLS_NONCE+x}" ]]; then
        local _nonce_provider="${1:-}"
        _nonce_provider="$(octo_provider_canonical "${_nonce_provider%%:*}" 2>/dev/null || printf '%s' "${_nonce_provider%%:*}")"
        if [[ "${PROVIDER_ENV_ARRAY[0]:-}" == env ]]; then
            if [[ "${PROVIDER_ENV_ARRAY[1]:-}" != "-i" ]]; then
                local _has_nonce_unset=false _prev_tok="" _tok
                for _tok in "${PROVIDER_ENV_ARRAY[@]}"; do
                    if [[ "$_prev_tok" == "-u" && "$_tok" == "OCTOPUS_EARNED_SKILLS_NONCE" ]]; then
                        _has_nonce_unset=true
                        break
                    fi
                    _prev_tok="$_tok"
                done
                if [[ "$_has_nonce_unset" != true ]]; then
                    PROVIDER_ENV_ARRAY=(env -u OCTOPUS_EARNED_SKILLS_NONCE "${PROVIDER_ENV_ARRAY[@]:1}")
                fi
            fi
        elif [[ "$_nonce_provider" == perplexity* || "$_nonce_provider" == openrouter* || "$_nonce_provider" == orcarouter* ]]; then
            PROVIDER_ENV_ARRAY=(_octo_run_model_without_earned_skills_nonce ${PROVIDER_ENV_ARRAY[@]+"${PROVIDER_ENV_ARRAY[@]}"})
        else
            PROVIDER_ENV_ARRAY=(env -u OCTOPUS_EARNED_SKILLS_NONCE ${PROVIDER_ENV_ARRAY[@]+"${PROVIDER_ENV_ARRAY[@]}"})
        fi
    fi
    # MCP forwards Mistral for OpenCode and Vibe. Inheriting CLI and shell
    # routes must not expose it to other providers. Explicit env assignments
    # inside an isolated route still select that route's configured credential.
    if [[ "${OCTOPUS_SECURITY_V870:-true}" == true && -n "${MISTRAL_API_KEY+x}" ]]; then
        local mistral_provider="${1:-}"
        mistral_provider="$(octo_provider_canonical "${mistral_provider%%:*}" 2>/dev/null || printf '%s' "${mistral_provider%%:*}")"
        local retain_mistral=false
        case "$mistral_provider" in
            vibe) retain_mistral=true ;;
            opencode)
                # Callers supply the model parsed from the final command. Older
                # one-argument callers can still provide an explicit seat/pin.
                local mistral_model="${2:-${OCTOPUS_OPENCODE_MODEL:-default}}"
                if [[ -z "${2:-}" && "${1:-}" == *:* ]]; then mistral_model="${1#*:}"; fi
                case "$mistral_model" in
                    openai/*|anthropic/*|google/*|opencode/*|openrouter/*) ;;
                    *) retain_mistral=true ;;  # Mistral and custom/default aliases may need it.
                esac
                ;;
        esac
        if [[ "$retain_mistral" != true ]]; then
            case "$mistral_provider" in
                perplexity|openrouter|orcarouter)
                    PROVIDER_ENV_ARRAY=(_octo_run_model_without_mistral_key ${PROVIDER_ENV_ARRAY[@]+"${PROVIDER_ENV_ARRAY[@]}"}) ;;
                *)
                    if [[ "${PROVIDER_ENV_ARRAY[0]:-}" == env ]]; then
                        PROVIDER_ENV_ARRAY=(env -u MISTRAL_API_KEY "${PROVIDER_ENV_ARRAY[@]:1}")
                    else
                        PROVIDER_ENV_ARRAY=(env -u MISTRAL_API_KEY ${PROVIDER_ENV_ARRAY[@]+"${PROVIDER_ENV_ARRAY[@]}"})
                    fi ;;
            esac
        fi
    fi
    return "$_rc"
}

_octo_build_provider_env_impl() {
    local requested_provider="${1:-}" provider
    provider="$(octo_provider_canonical "${requested_provider%%:*}" 2>/dev/null || printf '%s' "${requested_provider%%:*}")"
    PROVIDER_ENV_ARRAY=()

    if [[ "${OCTOPUS_SECURITY_V870:-true}" != "true" ]]; then
        return 0
    fi

    # v9.23: Propagate W3C trace headers into isolated env when present so
    # external CLIs (codex/agy/perplexity) participate in distributed traces.
    # SUPPORTS_TRACEPARENT was detected in v2.1.98+ (Bash subprocesses) and
    # v2.1.110+ added the same for SDK/headless sessions.
    local -a _trace_env=()
    if [[ -n "${TRACEPARENT:-}" ]]; then
        _trace_env+=("TRACEPARENT=${TRACEPARENT}")
    fi
    if [[ -n "${TRACESTATE:-}" ]]; then
        _trace_env+=("TRACESTATE=${TRACESTATE}")
    fi

    # v9.2.1: Try resolving env vars before building isolated env (Issue #177)
    case "$provider" in
        codex*)
            # Preserve Codex CLI provider configuration while keeping env
            # isolation. Codex supports OpenAI-compatible providers via
            # config.toml, where env_key may name a provider-specific key
            # (for example a router/proxy key) rather than OPENAI_API_KEY.
            local _codex_config_home="${CODEX_HOME:-$HOME/.codex}"
            local _codex_config="${_codex_config_home}/config.toml"
            local _codex_env_key="OPENAI_API_KEY"
            if [[ -f "$_codex_config" ]]; then
                _codex_env_key=""
                if command -v python3 >/dev/null 2>&1; then
                    _codex_env_key=$(python3 "${_provider_routing_lib_dir}/../helpers/read-codex-config.py" "$_codex_config" 2>/dev/null) || _codex_env_key=""
                fi
            fi
            if [[ -n "$_codex_env_key" ]]; then
                resolve_provider_env "$_codex_env_key" 2>/dev/null || true
            fi

            PROVIDER_ENV_ARRAY=(env -i "PATH=$PATH" "HOME=$HOME" \
                "TMPDIR=${TMPDIR:-/tmp}" "OCTOPUS_PROVIDER_CHILD=true")
            if [[ -n "${CODEX_HOME:-}" ]]; then
                PROVIDER_ENV_ARRAY+=("CODEX_HOME=${CODEX_HOME}")
            fi
            # Use the same local zone for Codex's reset message and its parser.
            if [[ -n "${TZ+x}" ]]; then
                PROVIDER_ENV_ARRAY+=("TZ=${TZ}")
            fi
            if [[ -n "$_codex_env_key" && -n "${!_codex_env_key:-}" ]]; then
                PROVIDER_ENV_ARRAY+=("${_codex_env_key}=${!_codex_env_key}")
            fi
            # codex has NO flag to disable its OSS/local-model auto-download
            # (verified against `codex exec --help`). Octopus instead gates that
            # pull externally via helpers/codex-run.sh. That shim runs inside this
            # isolated env, so forward the pull-guard opt-in contract here —
            # otherwise `env -i` strips it and the shim would refuse every OSS
            # dispatch (or, worse if absent, never see the user's opt-in/cap).
            local _oss_var
            for _oss_var in OCTOPUS_OLLAMA_ALLOW_PULL OCTOPUS_OLLAMA_MAX_PULL_GB OCTOPUS_OLLAMA_BIN OCTOPUS_CODEX_OSS_PATTERNS; do
                if [[ -n "${!_oss_var:-}" ]]; then
                    PROVIDER_ENV_ARRAY+=("${_oss_var}=${!_oss_var}")
                fi
            done
            if [[ ${#_trace_env[@]} -gt 0 ]]; then
                PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            fi
            ;;
        commandcode*)
            if [[ -z "${COMMAND_CODE_API_KEY:-}" ]]; then
                resolve_provider_env "COMMAND_CODE_API_KEY" 2>/dev/null || true
            fi
            PROVIDER_ENV_ARRAY=(env -i "PATH=$PATH" "HOME=$HOME" "TMPDIR=${TMPDIR:-/tmp}")
            [[ -n "${COMMAND_CODE_API_KEY:-}" ]] && PROVIDER_ENV_ARRAY+=("COMMAND_CODE_API_KEY=${COMMAND_CODE_API_KEY}")
            [[ -n "${CMD_ZDR:-}" ]] && PROVIDER_ENV_ARRAY+=("CMD_ZDR=${CMD_ZDR}")
            [[ -n "${OCTOPUS_COMMANDCODE_BIN:-}" ]] && PROVIDER_ENV_ARRAY+=("OCTOPUS_COMMANDCODE_BIN=${OCTOPUS_COMMANDCODE_BIN}")
            [[ -n "${OCTOPUS_COMMANDCODE_HEARTBEAT_SECS:-}" ]] && PROVIDER_ENV_ARRAY+=("OCTOPUS_COMMANDCODE_HEARTBEAT_SECS=${OCTOPUS_COMMANDCODE_HEARTBEAT_SECS}")
            [[ ${#_trace_env[@]} -gt 0 ]] && PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            return 0
            ;;
        agy*|antigravity)
            # Antigravity defaults to a minimal environment. Users who need
            # desktop/session inheritance can explicitly allow the full env.
            if [[ "${OCTOPUS_ALLOW_FULL_AGY_ENV:-false}" == "true" ]]; then
                if [[ "${OCTOPUS_SECURITY_V870:-true}" == "true" ]] && declare -f log_warn >/dev/null 2>&1; then
                    log_warn "Antigravity CLI inherits the parent shell environment because OCTOPUS_ALLOW_FULL_AGY_ENV=true."
                fi
                PROVIDER_ENV_ARRAY=()
            else
                PROVIDER_ENV_ARRAY=(env -i "PATH=$PATH" "HOME=$HOME" "TERM=${TERM:-dumb}" "TMPDIR=${TMPDIR:-/tmp}")
                if [[ -n "${AGY_AUTH_TOKEN:-}" ]]; then
                    PROVIDER_ENV_ARRAY+=("AGY_AUTH_TOKEN=${AGY_AUTH_TOKEN}")
                fi
                if [[ -n "${AGY_CONFIG:-}" ]]; then
                    PROVIDER_ENV_ARRAY+=("AGY_CONFIG=${AGY_CONFIG}")
                fi
                if [[ -n "${ANTIGRAVITY_API_KEY:-}" ]]; then
                    PROVIDER_ENV_ARRAY+=("ANTIGRAVITY_API_KEY=${ANTIGRAVITY_API_KEY}")
                fi
                # The bundled agy adapter runs inside this isolated environment,
                # so its documented safety and behavior controls must cross the
                # env -i boundary. These are configuration values, never ambient
                # credentials or arbitrary parent-shell state.
                local _agy_adapter_var
                for _agy_adapter_var in \
                    OCTOPUS_AGY_MODEL \
                    OCTOPUS_AGY_PRINT_TIMEOUT \
                    OCTOPUS_AGY_MAX_PAYLOAD_BYTES \
                    OCTOPUS_AGY_FORCE_INLINE \
                    OCTOPUS_AGY_NO_PTY_FALLBACK \
                    OCTOPUS_AGY_NO_RETRY \
                    OCTOPUS_AGY_SANDBOX \
                    OCTOPUS_AGY_RESEARCH_ONLY \
                    OCTOPUS_AGY_READ_ONLY \
                    OCTOPUS_AGY_ROLE \
                    OCTOPUS_AGY_INCLUDE_DIRS \
                    OCTOPUS_AGY_FALLBACK_MODELS \
                    _OCTOPUS_AGY_MODEL_USED_FILE; do
                    if [[ -n "${!_agy_adapter_var:-}" ]]; then
                        PROVIDER_ENV_ARRAY+=("${_agy_adapter_var}=${!_agy_adapter_var}")
                    fi
                done
                if [[ ${#_trace_env[@]} -gt 0 ]]; then
                    PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
                fi
            fi
            ;;
        kimi*)
            # Kimi defaults to a minimal environment (parity with codex/grok/agy).
            if [[ "${OCTOPUS_ALLOW_FULL_KIMI_ENV:-false}" == "true" ]]; then
                if [[ "${OCTOPUS_SECURITY_V870:-true}" == "true" ]] && declare -f log_warn >/dev/null 2>&1; then
                    log_warn "Kimi Code CLI inherits the parent shell environment because OCTOPUS_ALLOW_FULL_KIMI_ENV=true."
                fi
                PROVIDER_ENV_ARRAY=()
            else
                octopus_build_kimi_provider_env
                PROVIDER_ENV_ARRAY=("${KIMI_PROVIDER_ENV_ARRAY[@]}")
                if [[ ${#_trace_env[@]} -gt 0 ]]; then
                    PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
                fi
            fi
            ;;
        grok*)
            # Grok defaults to a minimal environment (parity with codex/agy).
            # Users needing full desktop/session inheritance can opt out.
            if [[ "${OCTOPUS_ALLOW_FULL_GROK_ENV:-false}" == "true" ]]; then
                if [[ "${OCTOPUS_SECURITY_V870:-true}" == "true" ]] && declare -f log_warn >/dev/null 2>&1; then
                    log_warn "Grok CLI inherits the parent shell environment because OCTOPUS_ALLOW_FULL_GROK_ENV=true."
                fi
                PROVIDER_ENV_ARRAY=()
            else
                if [[ -z "${XAI_API_KEY:-}" ]] && declare -f resolve_provider_env >/dev/null 2>&1; then
                    resolve_provider_env "XAI_API_KEY" 2>/dev/null || true
                fi
                PROVIDER_ENV_ARRAY=(env -i "PATH=$PATH" "HOME=$HOME" "TERM=${TERM:-dumb}" "TMPDIR=${TMPDIR:-/tmp}")
                if [[ -n "${XAI_API_KEY:-}" ]]; then
                    PROVIDER_ENV_ARRAY+=("XAI_API_KEY=${XAI_API_KEY}")
                fi
                if [[ ${#_trace_env[@]} -gt 0 ]]; then
                    PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
                fi
            fi
            ;;
        cursor-agent*)
            # Cursor CLI defaults to a minimal environment (parity with codex/agy/grok).
            # HOME must cross the boundary: `agent login` session state lives under
            # ~/.cursor. Users needing full desktop/session inheritance can opt out.
            if [[ "${OCTOPUS_ALLOW_FULL_CURSOR_AGENT_ENV:-false}" == "true" ]]; then
                if [[ "${OCTOPUS_SECURITY_V870:-true}" == "true" ]] && declare -f log_warn >/dev/null 2>&1; then
                    log_warn "Cursor CLI inherits the parent shell environment because OCTOPUS_ALLOW_FULL_CURSOR_AGENT_ENV=true."
                fi
                PROVIDER_ENV_ARRAY=()
            else
                if [[ -z "${CURSOR_API_KEY:-}" ]] && declare -f resolve_provider_env >/dev/null 2>&1; then
                    resolve_provider_env "CURSOR_API_KEY" 2>/dev/null || true
                fi
                PROVIDER_ENV_ARRAY=(env -i "PATH=$PATH" "HOME=$HOME" "TERM=${TERM:-dumb}" "TMPDIR=${TMPDIR:-/tmp}")
                if [[ -n "${CURSOR_API_KEY:-}" ]]; then
                    PROVIDER_ENV_ARRAY+=("CURSOR_API_KEY=${CURSOR_API_KEY}")
                fi
                # Cursor adapter controls are configuration, never credentials.
                local _cursor_adapter_var
                for _cursor_adapter_var in \
                    OCTOPUS_CURSOR_AGENT_MODEL \
                    OCTOPUS_CURSOR_AGENT_MODE \
                    OCTOPUS_CURSOR_AGENT_TIMEOUT \
                    OCTOPUS_CURSOR_AGENT_PROBE_TIMEOUT; do
                    if [[ -n "${!_cursor_adapter_var:-}" ]]; then
                        PROVIDER_ENV_ARRAY+=("${_cursor_adapter_var}=${!_cursor_adapter_var}")
                    fi
                done
                if [[ ${#_trace_env[@]} -gt 0 ]]; then
                    PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
                fi
            fi
            ;;
        perplexity*)
            # perplexity_execute is a shell function — env -i cannot exec it (#300)
            if [[ -z "${PERPLEXITY_API_KEY:-}" ]]; then
                resolve_provider_env "PERPLEXITY_API_KEY" 2>/dev/null || true
            fi
            return 0
            ;;
        openrouter*)
            # openrouter_execute is a shell function — env -i cannot exec it (#300)
            if [[ -z "${OPENROUTER_API_KEY:-}" ]]; then
                resolve_provider_env "OPENROUTER_API_KEY" 2>/dev/null || true
            fi
            return 0
            ;;
        orcarouter*)
            # orcarouter_execute is a shell function — env -i cannot exec it (#300)
            if [[ -z "${ORCAROUTER_API_KEY:-}" ]]; then
                resolve_provider_env "ORCAROUTER_API_KEY" 2>/dev/null || true
            fi
            return 0
            ;;
        openai-compatible|openai-tools|openai-compatible-agent)
            _octo_build_openai_tool_loop_env "openai-compatible-agent" ""
            [[ ${#_trace_env[@]} -gt 0 ]] && PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            return 0
            ;;
        atlascloud*)
            _octo_build_openai_tool_loop_env "atlascloud" "ATLASCLOUD_API_KEY"
            [[ ${#_trace_env[@]} -gt 0 ]] && PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            return 0
            ;;
        cheaperinference*)
            _octo_build_openai_tool_loop_env "cheaperinference" "CHEAPER_INFERENCE_API_KEY"
            [[ ${#_trace_env[@]} -gt 0 ]] && PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            return 0
            ;;
        uberllm*)
            _octo_build_openai_tool_loop_env "uberllm" "UBERLLM_API_KEY"
            [[ ${#_trace_env[@]} -gt 0 ]] && PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            return 0
            ;;
        api-route*)
            _octo_build_openai_tool_loop_env "api-route" "API_ROUTE_API_KEY"
            [[ ${#_trace_env[@]} -gt 0 ]] && PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            return 0
            ;;
        litellm*)
            _octo_build_openai_tool_loop_env "litellm" "LITELLM_API_KEY"
            [[ ${#_trace_env[@]} -gt 0 ]] && PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            return 0
            ;;
        anthropic-api*)
            # Only an explicitly supplied API key crosses this boundary.
            # Do not load CLI auth, ~/.env credentials, or gateway endpoints.
            PROVIDER_ENV_ARRAY=(env -i "PATH=$PATH" "HOME=$HOME" "TERM=${TERM:-dumb}")
            if [[ -n "${ANTHROPIC_API_KEY:-}" ]]; then
                PROVIDER_ENV_ARRAY+=("ANTHROPIC_API_KEY=${ANTHROPIC_API_KEY}")
            fi
            local _anthropic_adapter_var
            for _anthropic_adapter_var in OCTOPUS_ANTHROPIC_API_TIMEOUT OCTOPUS_ANTHROPIC_API_MAX_TOKENS; do
                if [[ -n "${!_anthropic_adapter_var:-}" ]]; then
                    PROVIDER_ENV_ARRAY+=("${_anthropic_adapter_var}=${!_anthropic_adapter_var}")
                fi
            done
            [[ ${#_trace_env[@]} -gt 0 ]] && PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            return 0
            ;;
        claude-sdk*)
            # v9.50.0: Agent SDK seat — the shim strips session markers and sets
            # ANTHROPIC_API_KEY itself; just make sure the SDK key is resolvable.
            if [[ -z "${CLAUDE_SDK_API_KEY:-}" ]] && declare -f resolve_provider_env >/dev/null 2>&1; then
                resolve_provider_env "CLAUDE_SDK_API_KEY" 2>/dev/null || true
            fi
            PROVIDER_ENV_ARRAY=(env)
            _octo_unset_foreign_provider_creds CLAUDE_SDK_API_KEY
            if [[ ${#_trace_env[@]} -gt 0 ]]; then
                PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            fi
            return 0
            ;;
        claude*)
            # A headless claude (or clarp wrapping it) must NOT inherit the parent
            # Claude Code session markers, or the inner `claude` hangs thinking it
            # is a nested child (council/agent-sync seat stalls at 0 bytes until
            # timeout). Strip them and all foreign provider credentials; keep
            # Claude's own auth/env (PATH/HOME/Anthropic credentials).
            # Codex runtime markers are stripped too: under a Codex host they
            # would make an Octopus run inside this claude child detect Codex
            # and reuse the outer Codex session (lib/host-runtime.sh).
            PROVIDER_ENV_ARRAY=(env)
            _octo_unset_foreign_provider_creds ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN
            PROVIDER_ENV_ARRAY+=(-u CLAUDECODE -u CLAUDE_CODE_CHILD_SESSION -u CLAUDE_CODE_SESSION_ID -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_CODE_EXECPATH -u CODEX_THREAD_ID -u CODEX_SESSION_ID -u CODEX_TASK_ID -u CODEX_SANDBOX -u CODEX_PLUGIN_ROOT "OCTOPUS_PROVIDER_CHILD=true")
            # A CLAUDE_PLUGIN_ROOT inside a Codex plugin cache is also a Codex
            # host signal (lib/host-runtime.sh); do not hand it to the child.
            if declare -F _octo_is_codex_plugin_cache >/dev/null 2>&1 && \
               _octo_is_codex_plugin_cache "${CLAUDE_PLUGIN_ROOT:-}"; then
                PROVIDER_ENV_ARRAY=(env -u CLAUDE_PLUGIN_ROOT "${PROVIDER_ENV_ARRAY[@]:1}")
            fi
            if [[ ${#_trace_env[@]} -gt 0 ]]; then
                PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            fi
            ;;
        copilot*)
            PROVIDER_ENV_ARRAY=(env)
            _octo_unset_foreign_provider_creds COPILOT_GITHUB_TOKEN GH_TOKEN GITHUB_TOKEN
            if [[ ${#_trace_env[@]} -gt 0 ]]; then
                PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            fi
            return 0
            ;;
        opencode*)
            local _oc_model="${2:-${OCTOPUS_OPENCODE_MODEL:-default}}"
            if [[ -z "${2:-}" && "${requested_provider}" == *:* ]]; then
                _oc_model="${requested_provider#*:}"
            fi
            PROVIDER_ENV_ARRAY=(env)
            case "$_oc_model" in
                openai/*)          _octo_unset_foreign_provider_creds OPENAI_API_KEY ;;
                anthropic/*)       _octo_unset_foreign_provider_creds ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ;;
                google/*)          _octo_unset_foreign_provider_creds GOOGLE_API_KEY GEMINI_API_KEY VERTEXAI_API_KEY ;;
                openrouter/*)      _octo_unset_foreign_provider_creds OPENROUTER_API_KEY ;;
                xai/*)             _octo_unset_foreign_provider_creds XAI_API_KEY ;;
                mistral/*)         _octo_unset_foreign_provider_creds MISTRAL_API_KEY ;;
                copilot/*|github-copilot/*) _octo_unset_foreign_provider_creds COPILOT_GITHUB_TOKEN GH_TOKEN GITHUB_TOKEN ;;
                opencode/*)        _octo_unset_foreign_provider_creds ;;
                *)
                    # Default or custom OpenCode aliases may resolve to any model provider;
                    # strip only non-model credentials and internal prompt-fence nonces.
                    PROVIDER_ENV_ARRAY+=(-u GH_TOKEN -u GITHUB_TOKEN -u COPILOT_GITHUB_TOKEN -u CLAUDE_SDK_API_KEY -u CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN -u OCTOPUS_WEBHOOK_TOKEN -u OCTOPUS_EARNED_SKILLS_NONCE)
                    ;;
            esac
            if [[ ${#_trace_env[@]} -gt 0 ]]; then
                PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            fi
            return 0
            ;;
        vibe*)
            PROVIDER_ENV_ARRAY=(env)
            _octo_unset_foreign_provider_creds MISTRAL_API_KEY
            if [[ ${#_trace_env[@]} -gt 0 ]]; then
                PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            fi
            return 0
            ;;
        qwen*)
            PROVIDER_ENV_ARRAY=(env)
            if [[ -n "${OPENAI_BASE_URL:-}" ]]; then
                _octo_unset_foreign_provider_creds QWEN_API_KEY OPENAI_API_KEY
            else
                _octo_unset_foreign_provider_creds QWEN_API_KEY
            fi
            if [[ ${#_trace_env[@]} -gt 0 ]]; then
                PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            fi
            return 0
            ;;
        ollama*)
            PROVIDER_ENV_ARRAY=(env)
            _octo_unset_foreign_provider_creds
            if [[ ${#_trace_env[@]} -gt 0 ]]; then
                PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            fi
            return 0
            ;;
        *)
            # Other providers: strip foreign provider credentials by default
            PROVIDER_ENV_ARRAY=(env)
            _octo_unset_foreign_provider_creds
            if [[ ${#_trace_env[@]} -gt 0 ]]; then
                PROVIDER_ENV_ARRAY+=("${_trace_env[@]}")
            fi
            return 0
            ;;
    esac
}

# Extracted to lib/models.sh: get_model_catalog, is_known_model, get_model_capability, list_models

# ═══════════════════════════════════════════════════════════════════════════════
# PRE-DISPATCH HEALTH CHECKS (v8.49.0)
# Verify provider CLI availability and credentials before running agents.
# ═══════════════════════════════════════════════════════════════════════════════

# v9.2.1: Resolve provider env vars that may be missing in non-interactive shells.
# On Ubuntu/Debian, ~/.bashrc has an interactive guard that skips env var exports
# when running from non-interactive shells (e.g. Claude Code's Bash tool).
# This function tries common alternative sources before giving up.
resolve_provider_env() {
    local var_name="$1"

    # var_name is interpolated into a `bash -c` program and into `export
    # "$var_name=..."` below. Today's only dynamic caller (the Codex config.toml
    # env_key path) filters it first, but validate here too so this stays safe
    # if a future caller passes something less controlled.
    if [[ ! "$var_name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        log DEBUG "resolve_provider_env: refusing invalid variable name '$var_name'"
        return 1
    fi

    # Already set — nothing to do
    [[ -n "${!var_name:-}" ]] && return 0

    # Try sourcing from ~/.profile (login shell config, no interactive guard)
    # Use a sentinel to isolate the var value from any stdout the profile may emit
    if [[ -f "$HOME/.profile" ]]; then
        local val
        val=$(bash -c "source \"\$HOME/.profile\" >/dev/null 2>&1; echo \"__OCTOPUS_ENV__\${${var_name}:-}\"" 2>/dev/null | grep '^__OCTOPUS_ENV__' | sed 's/^__OCTOPUS_ENV__//')
        if [[ -n "$val" ]]; then
            export "$var_name=$val"
            log DEBUG "Resolved $var_name from ~/.profile (non-interactive shell fallback)"
            return 0
        fi
    fi

    # Try static assignments from user env files and legacy shell rc files.
    # Do not read untrusted "$PWD/.env" unless explicitly opted in via
    # OCTOPUS_ALLOW_PROJECT_ENV=1, and always prefer "$HOME/.env" first.
    # Do not source .bashrc/.zshrc: they may contain interactive commands
    # or arbitrary startup code. Reject dynamic values rather than evaluating
    # substitutions while recovering credentials from older installations.
    local -a env_files=("$HOME/.env")
    if [[ "${OCTOPUS_ALLOW_PROJECT_ENV:-0}" == "1" ]]; then
        env_files+=("$PWD/.env")
    fi
    env_files+=("$HOME/.bashrc" "$HOME/.zshrc")

    local env_file
    for env_file in "${env_files[@]}"; do
        if [[ -f "$env_file" ]]; then
            local assignment val
            assignment=$(grep -m1 -E "^[[:space:]]*(export[[:space:]]+)?${var_name}=" "$env_file" 2>/dev/null || true)
            val="${assignment#*=}"
            val=$(printf '%s' "$val" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; s/^["'\'']\|["'\''"]$//g')
            if [[ "$val" == *'$'* || "$val" == *'`'* ]]; then
                continue
            fi
            if [[ -n "$val" ]]; then
                export "$var_name=$val"
                log DEBUG "Resolved $var_name from $env_file (non-interactive shell fallback)"
                return 0
            fi
        fi
    done

    return 1
}

# API-key providers are dispatchable only when the key exists and an explicit
# providers-config entry has both availability flags enabled. A missing provider
# section remains backward compatible with pre-provider config files: the live
# key is authoritative until the user explicitly configures the provider.
octo_api_key_provider_is_available() {
    local provider="$1"
    local env_var="$2"
    local config_file="${PROVIDERS_CONFIG_FILE:-${WORKSPACE_DIR:-${HOME}/.claude-octopus}/.providers-config}"
    local configured_state="absent"

    provider="$(octo_provider_canonical "$provider" 2>/dev/null || printf '%s' "$provider")"
    if declare -f octo_provider_allowed >/dev/null 2>&1 && ! octo_provider_allowed "$provider"; then
        return 1
    fi
    if [[ -z "${!env_var:-}" ]]; then
        resolve_provider_env "$env_var" 2>/dev/null || true
    fi
    [[ -n "${!env_var:-}" ]] || return 1

    if [[ -f "$config_file" ]]; then
        configured_state="$(awk -v target="$provider" '
            /^  [[:alnum:]_-]+:[[:space:]]*$/ {
                section = $0
                sub(/^  /, "", section)
                sub(/:[[:space:]]*$/, "", section)
                in_target = (section == target)
                if (in_target) seen = 1
                next
            }
            in_target && /^    enabled:[[:space:]]*/ {
                enabled = $0
                sub(/^    enabled:[[:space:]]*/, "", enabled)
                gsub(/[[:space:]\"]/, "", enabled)
            }
            in_target && /^    api_key_set:[[:space:]]*/ {
                key_set = $0
                sub(/^    api_key_set:[[:space:]]*/, "", key_set)
                gsub(/[[:space:]\"]/, "", key_set)
            }
            END {
                if (seen) print enabled "|" key_set
                else print "absent"
            }
        ' "$config_file" 2>/dev/null)" || return 1
    fi

    [[ "$configured_state" == "absent" || "$configured_state" == "true|true" ]]
}

# [EXTRACTED to lib/dispatch.sh in v9.7.7]

# [EXTRACTED to lib/dispatch.sh in v9.7.7]

# Migrate stale model names and structural config changes
# Runs once per session; rewrites config file in-place if migration needed.
_PROVIDER_CONFIG_MIGRATED="${_PROVIDER_CONFIG_MIGRATED:-false}"
migrate_provider_config() {
    [[ "$_PROVIDER_CONFIG_MIGRATED" == "true" ]] && return 0
    _PROVIDER_CONFIG_MIGRATED=true

    local config_file="${HOME}/.claude-octopus/config/providers.json"
    [[ -f "$config_file" ]] || return 0
    command -v jq &>/dev/null || return 0

    local version
    if ! version=$(jq -r '
        def object_or_missing($key):
            (has($key) | not) or (.[$key] | type == "object");
        if type == "object" and
           object_or_missing("providers") and
           object_or_missing("routing") and
           object_or_missing("tiers") and
           object_or_missing("overrides")
        then (.version // "1.0")
        else error("invalid provider configuration object")
        end
    ' "$config_file" 2>/dev/null); then
        log "WARN" "Provider config ${config_file} is not a valid provider configuration object; migration skipped and the file left unchanged"
        return 0
    fi

    # v3.0 Migration (structural refactor). The user's file is deep-merged over
    # the v3.0 template, so the migration only fills in missing defaults and the
    # version stamp: keys it does not own (routing.features.*, provider sub-keys
    # such as installed:false, overrides, frontier policy) are never dropped.
    if [[ "$version" != "3.0" ]]; then
        log "INFO" "Migrating provider config from v$version to v3.0 schema"
        local tmp_file="${config_file}.tmp.$$"

        # Extract existing model preferences to seed v3.0
        local codex_model
        codex_model=$(jq -r '.providers.codex.model // .providers.codex.default // "gpt-6.2-sol"' "$config_file" 2>/dev/null) || codex_model="gpt-6.2-sol"

        cat > "$tmp_file" << 'EOF'
{
  "version": "3.0",
  "providers": {
    "codex": {
      "default": "gpt-6.2-sol",
      "fallback": "gpt-6.1-terra",
      "spark": "gpt-5.6-luna",
      "mini": "gpt-5.6-luna",
      "reasoning": "gpt-6.2-sol",
      "large_context": "gpt-6.2-sol"
    },
    "agy": {
      "default": "Gemini 3.1 Pro (High)",
      "fallback": "Gemini 3.5 Flash (High)",
      "flash": "Gemini 3.5 Flash (Low)"
    },
    "claude": {
      "default": "claude-sonnet-5",
      "budget": "claude-haiku-4.5",
      "opus": "claude-opus-5"
    }
  },
  "routing": {
    "phases": {
      "deliver": "codex:default",
      "review": "codex:default",
      "security": "codex:reasoning",
      "research": "agy"
    },
    "roles": {
      "researcher": "perplexity"
    }
  },
  "tiers": {
    "budget": { "codex": "mini", "claude": "budget", "agy": "flash" },
    "standard": { "codex": "default", "claude": "default", "agy": "default" },
    "premium": { "codex": "default", "claude": "opus", "agy": "default" }
  },
  "overrides": {}
}
EOF
        # jq -s reads both files as data (no string interpolation).
        if jq -s --arg codex_model "$codex_model" '
            def object_or_missing($key):
                (has($key) | not) or (.[$key] | type == "object");
            def valid_config:
                type == "object" and
                object_or_missing("providers") and
                object_or_missing("routing") and
                object_or_missing("tiers") and
                object_or_missing("overrides");
            if length == 2 and (.[0] | type == "object") and (.[1] | valid_config)
            then (.[0] | .providers.codex.default = $codex_model) * .[1] | .version = "3.0"
            else error("providers.json is not a valid provider configuration object")
            end
        ' "$tmp_file" "$config_file" > "${tmp_file}.2" 2>/dev/null && mv "${tmp_file}.2" "$config_file"; then
            log "INFO" "Migration to v3.0 complete"
        else
            rm -f "${tmp_file}.2"
            log "WARN" "Provider config migration to v3.0 failed; ${config_file} left unchanged"
        fi
        rm -f "$tmp_file"

        # v8.49.0: Clear stale model cache after migration
        _octo_cache_to_clear="$(octo_model_cache_file 2>/dev/null)" || _octo_cache_to_clear=""
        [[ -n "$_octo_cache_to_clear" ]] && rm -f "$_octo_cache_to_clear" 2>/dev/null
        unset _octo_cache_to_clear
    fi

    local changed=false
    local tmp_file="${config_file}.tmp.$$"
    local content
    content=$(<"$config_file")

    # Gemini CLI no longer serves individual Google seats. Keep old provider
    # IDs as input aliases, but rewrite persisted config so no future process
    # can rediscover or launch the retired executable. Direct Gemini model IDs
    # are not valid Antigravity CLI labels, so stale exact-model overrides are
    # intentionally reset to Antigravity defaults/capabilities.
    if echo "$content" | jq -e '
        (.providers.gemini? != null) or
        (.overrides.gemini? != null) or
        ([.tiers[]?.gemini?] | any(. != null)) or
        ([.routing.phases[]?, .routing.roles[]?] | any(
            (type == "string" and (startswith("gemini"))) or
            (type == "object" and .provider? == "gemini")
        ))
    ' >/dev/null 2>&1; then
        content=$(echo "$content" | jq '
            def migrate_google_target:
                if type == "string" then
                    if . == "gemini" then "agy"
                    elif startswith("gemini:") then
                        (split(":")[1]) as $cap |
                        if ($cap == "default" or $cap == "flash" or $cap == "fallback")
                        then "agy:" + $cap else "agy" end
                    else . end
                elif type == "object" and .provider? == "gemini" then
                    .provider = "agy" | if .model? then .model = "default" else . end
                else . end;
            .providers.agy //= {
                "default": "Gemini 3.1 Pro (High)",
                "fallback": "Gemini 3.5 Flash (High)",
                "flash": "Gemini 3.5 Flash (Low)"
            } |
            del(.providers.gemini) |
            if .overrides.gemini? != null and .overrides.agy? == null
                then .overrides.agy = "default" else . end |
            del(.overrides.gemini) |
            .tiers = ((.tiers // {}) | with_entries(
                .value |= (
                    if .gemini? != null and .agy? == null then .agy = .gemini else . end |
                    del(.gemini)
                )
            )) |
            .routing = (.routing // {}) |
            .routing.phases = ((.routing.phases // {}) | with_entries(.value |= migrate_google_target)) |
            .routing.roles = ((.routing.roles // {}) | with_entries(.value |= migrate_google_target))
        ' 2>/dev/null) || return 0
        changed=true
        log "INFO" "Migrating retired Gemini provider settings to Antigravity"
    fi

    # Codex retired Spark on 2026-09-14. Its slots, tiers and routes move to the model
    # behind codex:spark, so a budget setting does not fall back to a costlier default.
    local spark_migrated
    spark_migrated=$(echo "$content" | jq '
        def live: if . == "gpt-5.3-codex-spark" then "gpt-5.6-luna" else . end;
        def live_codex: if type == "object" then map_values(live) else live end;
        def live_route:
            if . == "codex:gpt-5.3-codex-spark" then "codex:gpt-5.6-luna"
            elif type == "object" and .provider? == "codex" then live_codex
            else . end;
        if (.providers.codex? | type) == "object" then .providers.codex |= live_codex else . end |
        if .overrides.codex? != null then .overrides.codex |= live_codex else . end |
        if (.tiers? | type) == "object" then .tiers |= map_values(
            if type == "object" and .codex? != null then .codex |= (live_route | live_codex) else . end
        ) else . end |
        if (.routing.phases? | type) == "object" then .routing.phases |= map_values(live_route) else . end |
        if (.routing.roles? | type) == "object" then .routing.roles |= map_values(live_route) else . end
    ' 2>/dev/null) || spark_migrated=""
    if [[ -n "$spark_migrated" && "$spark_migrated" != "$(echo "$content" | jq . 2>/dev/null)" ]]; then
        log "WARN" "Migrating retired Codex model in config: 'gpt-5.3-codex-spark' → 'gpt-5.6-luna'"
        content="$spark_migrated"
        changed=true
    fi

    # Map of paths to check for stale models
    local -a stale_paths=(
        '.providers.codex.default'
        '.providers.codex.fallback'
        '.providers.codex.mini'
        '.providers.codex.spark'
        '.providers.codex.reasoning'
        '.providers.codex.large_context'
        '.overrides.codex'
    )

    for path in "${stale_paths[@]}"; do
        local current_val updated
        current_val=$(echo "$content" | jq -r "$path // empty" 2>/dev/null) || continue
        [[ -z "$current_val" || "$current_val" == "null" ]] && continue
        # Capability slots can hold deliberate older pins (earlier templates seeded
        # reasoning and large_context with gpt-5.6-sol), so only the IDs Codex
        # retires on 2026-12-23 move.
        case "$path" in
            *.spark|*.reasoning|*.large_context)
                case "$current_val" in gpt-5.6|gpt-5.6-sol|gpt-5.6-terra) ;; *) continue ;; esac ;;
        esac

        local replacement=""
        case "$current_val" in
            gpt-5-codex-mini|gpt-5.1-codex-mini)
                if [[ "$path" == '.providers.codex.mini' ]]; then replacement="gpt-5.6-luna"; fi ;;
            claude-sonnet-4-5|claude-sonnet-4-5-20250514|claude-3-5-sonnet*|claude-sonnet-4*)
                if [[ "$path" == *codex* ]]; then replacement="gpt-6.2-sol"; fi ;;
            gpt-4o*|gpt-4-turbo*|gpt-4-*|o1-*|chatgpt-*)
                replacement="gpt-6.2-sol" ;;
            gpt-5.5|gpt-5.5-pro|gpt-5.4|gpt-5.4-pro|gpt-5.3-codex|gpt-5.2-codex|gpt-5.1-codex-max)
                replacement="gpt-6.2-sol" ;;  # gpt-5.x line predates GPT-5.6 (#798). Exact names, not wildcards —
                                               # gpt-5.4-mini is a distinct current tier, not stale
            gpt-5.6|gpt-5.6-sol)
                replacement="gpt-6.2-sol" ;;   # Codex retires GPT-5.6 Sol and Terra on 2026-12-23
            gpt-5.6-terra)
                replacement="gpt-6.1-terra" ;;
        esac

        if [[ -n "$replacement" ]]; then
            log "WARN" "Migrating stale model in config: ${path} '${current_val}' → '${replacement}'"
            # --arg blocks injection (v8.49.0); a failed update must not blank the candidate.
            updated=$(echo "$content" | jq --arg val "$replacement" "${path} = \$val" 2>/dev/null) || continue
            [[ -n "$updated" ]] || continue
            content="$updated"
            changed=true
        fi
    done

    if [[ "$changed" == "true" ]]; then
        if ! { echo "$content" > "$tmp_file" && mv "$tmp_file" "$config_file"; }; then
            rm -f "$tmp_file" 2>/dev/null
            log "WARN" "Could not update ${config_file}; saved model names are unchanged"
            return 0
        fi
        log "INFO" "Updated ${config_file} with current model names"
        # v8.49.0: Clear model cache after stale name migration
        _octo_cache_to_clear="$(octo_model_cache_file 2>/dev/null)" || _octo_cache_to_clear=""
        [[ -n "$_octo_cache_to_clear" ]] && rm -f "$_octo_cache_to_clear" 2>/dev/null
        unset _octo_cache_to_clear
    fi
}

# Set provider model in config file
# Usage: set_provider_model <provider> <model> [--session]
set_provider_model() {
    local provider
    provider="$(octo_provider_canonical "${1:-}" 2>/dev/null || printf '%s' "${1:-}")"
    local model="$2"
    local session_only="${3:-}"
    local config_file="${HOME}/.claude-octopus/config/providers.json"

    # v8.49.0: Provider whitelist validation
    if ! octo_model_config_provider_valid "$provider"; then
        if [[ "${4:-}" != "--force" ]]; then
            echo "ERROR: Unknown provider '$provider'. Valid: $(octo_model_config_provider_list)" >&2
            echo "  Use --force to set a custom provider (e.g., for local proxies)" >&2
            return 1
        fi
        # With --force, still validate format
        if [[ ! "$provider" =~ ^[a-z0-9-]+$ ]]; then
            echo "ERROR: Invalid provider name format (must be lowercase alphanumeric with hyphens)" >&2
            return 1
        fi
    fi

    # Validate model name (v8.49.0 hardened)
    if ! validate_model_name "$model"; then
        echo "ERROR: Invalid model name: '$model'" >&2
        echo "  Model names must not contain shell metacharacters (spaces, ;, |, &, \$, \`, quotes)" >&2
        echo "  Examples: gpt-6.2-sol, default, claude-opus-5" >&2
        return 1
    fi
    if ! octo_model_automatic_target_allowed "$model" "$provider"; then
        echo "ERROR: '$model' is explicit-only and cannot be stored in providers.json" >&2
        echo "  Use a one-command environment pin or an exact model-qualified seat" >&2
        return 1
    fi

    # Ensure config file exists and is v3.0
    if [[ ! -f "$config_file" ]]; then
        mkdir -p "$(dirname "$config_file")"
        cat > "$config_file" << 'EOF'
{
  "version": "3.0",
  "providers": {
    "codex": {
      "default": "gpt-6.2-sol",
      "fallback": "gpt-6.1-terra",
      "spark": "gpt-5.6-luna",
      "mini": "gpt-5.6-luna",
      "reasoning": "gpt-6.2-sol",
      "large_context": "gpt-6.2-sol"
    },
    "agy": {
      "default": "Gemini 3.1 Pro (High)",
      "fallback": "Gemini 3.5 Flash (High)",
      "flash": "Gemini 3.5 Flash (Low)"
    },
    "claude": {
      "default": "claude-sonnet-5",
      "budget": "claude-haiku-4.5",
      "opus": "claude-opus-5"
    }
  },
  "routing": {
    "phases": {
      "deliver": "codex:default",
      "review": "codex:default",
      "security": "codex:reasoning",
      "research": "agy"
    }
  },
  "tiers": {
    "budget": { "codex": "mini", "claude": "budget", "agy": "flash" },
    "standard": { "codex": "default", "claude": "default", "agy": "default" },
    "premium": { "codex": "default", "claude": "opus", "agy": "default" }
  },
  "overrides": {}
}
EOF
    else
        migrate_provider_config
    fi

    # Check if jq is available
    if ! command -v jq &> /dev/null; then
        echo "ERROR: jq is required for model configuration" >&2
        return 1
    fi

    # Update config file (v8.49.0: atomic + jq --arg for injection safety)
    if [[ "$session_only" == "--session" ]]; then
        atomic_json_update "$config_file" '.overrides[$p] = $m' --arg p "$provider" --arg m "$model"
        echo "✓ Set session override: $provider → $model"
    else
        atomic_json_update "$config_file" '.providers[$p].default = $m' --arg p "$provider" --arg m "$model"
        echo "✓ Set default model: $provider → $model"
    fi

    # v8.49.0: Clear model resolution cache after config change
    local persistent_cache
    persistent_cache="$(octo_model_cache_file 2>/dev/null)" || persistent_cache=""
    rm -f "$persistent_cache"
}

# Reset provider model to defaults
# Usage: reset_provider_model <provider|all>
reset_provider_model() {
    local provider="${1:-}"
    if [[ "$provider" != "all" ]]; then
        provider="$(octo_provider_canonical "$provider" 2>/dev/null || printf '%s' "$provider")"
    fi
    local config_file="${HOME}/.claude-octopus/config/providers.json"

    if [[ ! -f "$config_file" ]]; then
        echo "No configuration file found"
        return 0
    fi

    if ! command -v jq &> /dev/null; then
        echo "ERROR: jq is required for model configuration" >&2
        return 1
    fi

    if [[ "$provider" == "all" ]]; then
        # Clear all overrides (v8.49.0: atomic)
        atomic_json_update "$config_file" '.overrides = {}'
        echo "✓ Cleared all model overrides"
    elif octo_model_config_provider_valid "$provider"; then
        # Clear specific override (v8.49.0: atomic + jq --arg)
        atomic_json_update "$config_file" 'del(.overrides[$p])' --arg p "$provider"
        echo "✓ Cleared $provider override"
    else
        echo "ERROR: Invalid provider '$provider'. Use one of: $(octo_model_config_provider_list), or 'all'" >&2
        return 1
    fi

    # v8.49.0: Clear model resolution cache after config change
    local persistent_cache
    persistent_cache="$(octo_model_cache_file 2>/dev/null)" || persistent_cache=""
    rm -f "$persistent_cache"
}

# Provider lockout + history protocol has a single owner: lib/provider-lockout.sh.
# It was previously defined here AND in the sibling file, differing only in the
# fallback provider, so source order silently decided routing behaviour.
if ! declare -f get_alternate_provider >/dev/null 2>&1; then
    _lockout_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    # shellcheck source=/dev/null
    source "${_lockout_dir}/provider-lockout.sh" 2>/dev/null || true
fi




# ═══════════════════════════════════════════════════════════════════════════════
# COST TRANSPARENCY (v7.18.0 - P0.0, enhanced v8.5)
# ═══════════════════════════════════════════════════════════════════════════════

# Check if provider is using API keys (costs money per call)
is_api_based_provider() {
    local provider cost_class
    provider="$(octo_provider_canonical "${1:-}" 2>/dev/null || printf '%s' "${1:-}")"
    cost_class="$(octo_provider_cost_class "$provider" 2>/dev/null || printf '%s' metered)"

    case "$cost_class" in
        metered) return 0 ;;
        bundled|local) return 1 ;;
        variable) ;;
        *) return 0 ;;  # Unknown metadata remains cost-conservative.
    esac

    # Variable providers can use either a subscription/session or a metered
    # credential. Keep only auth-state decisions here; the provider inventory
    # and its base cost policy remain registry-owned.
    case "$provider" in
        codex) [[ -n "${OPENAI_API_KEY:-}" ]] ;;
        commandcode) [[ -n "${COMMAND_CODE_API_KEY:-}" ]] ;;
        qwen)
            if declare -f qwen_auth_method >/dev/null 2>&1 && [[ "$(qwen_auth_method 2>/dev/null || true)" == "oauth" ]]; then
                return 1
            fi
            return 0
            ;;
        *) return 0 ;;  # Variable backend is unknown: assume metered.
    esac
}
