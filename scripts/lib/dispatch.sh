#!/usr/bin/env bash
_profile_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "${_profile_lib_dir}/agent-spec.sh" 2>/dev/null || true
source "${_profile_lib_dir}/provider-registry.sh" || { echo "dispatch: failed to load provider-registry.sh" >&2; return 1 2>/dev/null || exit 1; }
source "${_profile_lib_dir}/atlascloud.sh" || return 1
source "${_profile_lib_dir}/cheaperinference.sh" || return 1
source "${_profile_lib_dir}/uberllm.sh" || return 1
source "${_profile_lib_dir}/trustedrouter.sh" || return 1
source "${_profile_lib_dir}/api-route.sh" || return 1
source "${_profile_lib_dir}/litellm.sh" || return 1
source "${_profile_lib_dir}/claude-native.sh" || return 1
if ! declare -f get_model_capability >/dev/null 2>&1; then
    source "${_profile_lib_dir}/models.sh" 2>/dev/null || true
fi
if ! declare -f octopus_resolve_reasoning_level >/dev/null 2>&1; then
    source "${_profile_lib_dir}/execution-profile.sh" 2>/dev/null || true
fi
if ! declare -f cursor_agent_resolve_mode >/dev/null 2>&1; then
    source "${_profile_lib_dir}/cursor-agent.sh" 2>/dev/null || true
fi
if ! declare -f octo_codex_model_version_ok >/dev/null 2>&1; then
    source "${_profile_lib_dir}/provider-versions.sh" 2>/dev/null || true
fi
if ! declare -f octo_frontier_maybe_escalate >/dev/null 2>&1; then
    source "${_profile_lib_dir}/frontier-escalation.sh" 2>/dev/null || true
fi
# Claude Octopus — Agent Dispatch & Model Resolution
# ═══════════════════════════════════════════════════════════════════════════════
# Extracted from orchestrate.sh in v9.7.7 monolith decomposition.
# Contains: get_agent_command, get_agent_model, validate_model_allowed,
#           apply_tool_policy, apply_persona, get_agent_readonly,
#           get_role_budget_proportion, enforce_context_budget
# Source-safe: no main execution block.
# ═══════════════════════════════════════════════════════════════════════════════

# shellcheck source=scripts/lib/json-contract.sh
source "${_profile_lib_dir}/json-contract.sh" || return 1

#                    gpt-5.4-mini (budget), gpt-5 (standard), gpt-5.2, gpt-5.1
# - OpenAI explicit-only: gpt-6.3-astra and gpt-6.2-astra (never auto-selected)
# - OpenAI retired (explicit legacy pins only): o3, o3-pro, o3-mini, gpt-5.2-codex
# - OpenAI Large Context: gpt-4.1 (1M ctx, API-key only), gpt-5.4 (1M ctx, API-key only)
# - Google Antigravity CLI: agy --print stdin dispatch, optional OCTOPUS_AGY_MODEL
# Note: "API-key only" models require OPENAI_API_KEY; they are NOT available via ChatGPT subscription/OAuth.

_octopus_is_safe_openai_compatible_dispatch_value() {
    local value="$1"
    [[ -z "$value" ]] && return 1
    [[ "$value" == *$'\n'* || "$value" == *$'\r'* ]] && return 1
    [[ "$value" == *"\\"* ]] && return 1
    case "$value" in
        *[[:space:]]*|*\*|*";"*|*"|"*|*"&"*|*'$'*|*'`'*|*"'"*|*'"'*|*"("*|*")"*|*"<"*|*">"*|*"!"*|*"*"*|*"?"*|*"["*|*"]"*|*"{"*|*"}"*)
            return 1
            ;;
    esac
    return 0
}

_octopus_is_safe_env_var_name() {
    [[ "${1:-}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]
}

_octopus_hex_encode_kimi_model() {
    local model="$1" encoded
    encoded="$(LC_ALL=C printf '%s' "$model" | od -An -v -tx1 | tr -d '[:space:]')" || return 1
    [[ "$encoded" =~ ^([0-9A-Fa-f][0-9A-Fa-f])+$ ]] || return 1
    printf '%s\n' "$encoded"
}

_octopus_claude_reasoning_fragment() {
    local level="$1" policy="${2:-best_effort}"
    if [[ "${SUPPORTS_EFFORT_COMMAND:-false}" != "true" ||
          "${SUPPORTS_EFFORT_CLI_FLAG:-false}" != "true" ]]; then
        return 0
    fi
    octopus_reasoning_cli_fragment claude "$level" "$policy"
}

# Exact model pins must stay exact, so an unsafe Fable security pin is rejected
# instead of being silently rerouted to a different model.
_octopus_validate_exact_claude_dispatch_model() {
    local model="${1:-}" role="${2:-}" agent_type="${3:-}" phase="${4:-}" prompt_bytes="${5:-0}"
    [[ "$agent_type" == *:* ]] || return 0
    if ! octo_agent_spec_exact_role_allowed "$agent_type" "$role" "$phase"; then
        log "ERROR" "Exact Fable 5 model pins cannot be used for security dispatches"
        return 1
    fi
    if declare -f fable5_is_model >/dev/null 2>&1 && fable5_is_model "$model"; then
        if ! fable5_prompt_within_budget "$prompt_bytes"; then
            log "ERROR" "Exact Fable 5 model pin exceeds the configured input ceiling"
            return 1
        fi
    fi
    return 0
}

# Model-qualified seats must stay exact, so the validator above rejects an
# oversized Fable prompt. Non-exact environment pins may use the documented
# non-Fable fallback instead, but the replacement still has to be safe to place
# in the legacy command string.
_octopus_apply_nonexact_fable_input_gate() {
    local model="${1:-}" agent_type="${2:-}" prompt_bytes="${3:-0}"
    if [[ "$agent_type" == *:* ]] ||
       ! declare -f fable5_is_model >/dev/null 2>&1 ||
       ! fable5_is_model "$model"; then
        printf '%s\n' "$model"
        return 0
    fi

    local gate_rc=0 fallback_model=""
    fable5_prompt_within_budget "$prompt_bytes" || gate_rc=$?
    case "$gate_rc" in
        0)
            printf '%s\n' "$model"
            return 0
            ;;
        1)
            fallback_model="$(fable5_fallback_model)"
            if ! validate_model_name "$fallback_model"; then
                log "ERROR" "Invalid Fable 5 fallback model"
                return 1
            fi
            local provider=claude
            [[ "$agent_type" != claude-sdk* ]] || provider=claude-sdk
            # The configured fallback is the user's choice; only a substitute needs the check.
            local requested_fallback="$fallback_model"
            fallback_model="$(_octopus_allowed_model_or_fallback "$provider" "$fallback_model")" || return 1
            if [[ "$fallback_model" != "$requested_fallback" ]] && ! _octopus_allowlist_fallback_ok "$fallback_model" "$provider"; then
                log "ERROR" "Prompt is too large for Fable 5, and the $provider allowlist has no model that can replace it"
                return 1
            fi
            log "WARN" "Fable 5 input gate: ${prompt_bytes} bytes exceeds ${OCTOPUS_FABLE5_MAX_INPUT_BYTES:-524288}; using ${fallback_model} before dispatch"
            printf '%s\n' "$fallback_model"
            ;;
        *)
            log "ERROR" "Invalid Fable 5 input-gate configuration"
            return 1
            ;;
    esac
}

_octopus_openai_compatible_runtime_config() {
    local provider="$1"
    local config_provider="$provider" base_url api_key_env credential_value
    provider="${provider%%:*}"
    if declare -f octo_provider_canonical >/dev/null 2>&1; then
        provider="$(octo_provider_canonical "$provider" 2>/dev/null || printf '%s' "$provider")"
    fi
    config_provider="$provider"
    case "$provider" in
        openai-compatible|openai-tools|openai-compatible-agent) config_provider="openai-compatible-agent" ;;
    esac

    base_url="$(octopus_provider_definition_field "$config_provider" base_url)"
    [[ -n "$base_url" ]] || base_url="${OPENAI_COMPAT_BASE_URL:-}"

    api_key_env="$(octopus_provider_definition_field "$config_provider" api_key_env)"
    [[ -n "$api_key_env" ]] || api_key_env="${OPENAI_COMPAT_API_KEY_ENV:-OPENAI_API_KEY}"

    if [[ -z "$base_url" ]]; then
        log ERROR "OpenAI-compatible provider '$config_provider' has no base_url in providers.json and OPENAI_COMPAT_BASE_URL is unset"
        return 1
    fi
    case "$base_url" in
        http://*|https://*) ;;
        *)
            log ERROR "OpenAI-compatible provider '$config_provider' requires an http(s) base_url"
            return 1
            ;;
    esac
    if ! _octopus_is_safe_openai_compatible_dispatch_value "$base_url"; then
        log ERROR "Invalid OpenAI-compatible base_url for provider '$provider'"
        return 1
    fi
    if [[ "$base_url" == http://* ]] &&
       [[ ! "$base_url" =~ ^http://(localhost|127\.0\.0\.1)(:[0-9]+)?(/|$) ]]; then
        log ERROR "OpenAI-compatible provider '$config_provider' requires HTTPS for non-loopback endpoints"
        return 1
    fi
    if ! _octopus_is_safe_env_var_name "$api_key_env"; then
        log ERROR "Invalid api_key_env for OpenAI-compatible provider '$provider': '$api_key_env'"
        return 1
    fi
    credential_value="$(printenv "$api_key_env" 2>/dev/null || true)"
    if [[ -z "$credential_value" ]]; then
        log ERROR "OpenAI-compatible provider '$config_provider' requires credential env '$api_key_env', but it is unset"
        return 1
    fi

    printf '%s\t%s\n' "$base_url" "$api_key_env"
}

# ── Does a resolved codex model name indicate an OSS/local model that codex
#    serves through ollama (and would silently auto-pull)? codex's built-in OSS
#    family is gpt-oss*; ollama-served models also carry a size tag like ':120b'.
#    Cloud codex models (gpt-6.x, gpt-5.x, gpt-4.1) never use that tag
#    form, so this stays conservative and leaves normal codex dispatch untouched.
#    NOTE: keep in sync with _codex_model_is_oss() in helpers/codex-run.sh. ──
_codex_dispatch_is_oss_model() {
    local m="$1"
    [[ -z "$m" ]] && return 1
    # Preserve the caller's nocasematch setting instead of forcing it off.
    local _restore_nocasematch
    _restore_nocasematch=$(shopt -p nocasematch || true)
    shopt -s nocasematch
    local rc=1
    if [[ "$m" == gpt-oss* ]] || [[ "$m" =~ :[0-9]+(\.[0-9]+)?b$ ]]; then
        rc=0
    elif [[ -n "${OCTOPUS_CODEX_OSS_PATTERNS:-}" && "$m" =~ ${OCTOPUS_CODEX_OSS_PATTERNS} ]]; then
        rc=0
    fi
    eval "${_restore_nocasematch:-shopt -u nocasematch}"
    return $rc
}

_octopus_require_codex_model_version() {
    local model="$1" minimum installed_version
    minimum="$(octo_codex_model_min_version "$model")" || return 1
    [[ -n "$minimum" ]] || return 0
    installed_version="$(octo_codex_installed_version)"
    if [[ "$installed_version" == unknown ]] || ! octo_version_ok "$installed_version" "$minimum"; then
        log "ERROR" "$model requires Codex CLI ${minimum}+; found ${installed_version}"
        return 1
    fi
}

# ── Build the `codex exec` dispatch string. For OSS/local models, wrap it in the
#    pull-guard shim (helpers/codex-run.sh) so codex cannot fire an unbounded
#    `ollama pull` for an absent multi-GB model unless OCTOPUS_OLLAMA_ALLOW_PULL
#    is set — closing the codex-side vector that ollama-run.sh does not cover.
#    Cloud models are emitted unchanged (zero behavior change for the common path). ──
_build_codex_exec_command() {
    local model="$1" sandbox_flag="$2" reasoning_fragment="${3:-}"
    _octopus_require_codex_model_version "$model" || return 1
    local base="codex exec --skip-git-repo-check --model ${model}"
    if [[ "${OCTOPUS_REFINEMENT_JUDGE:-false}" == true ]]; then
        local judge_policy
        # The policy helper emits only fixed flags and restricted server names.
        judge_policy="$(python3 "${PLUGIN_DIR}/scripts/helpers/refinement-codex-policy.py")" || return 1
        base+=" ${judge_policy}"
        sandbox_flag="" # The scoped permissions profile replaces the legacy preset.
    fi
    [[ -n "$reasoning_fragment" ]] && base+=" ${reasoning_fragment}"
    base+=" ${sandbox_flag} -"
    if _codex_dispatch_is_oss_model "$model"; then
        echo "${PLUGIN_DIR}/scripts/helpers/codex-run.sh ${base}"
    else
        echo "$base"
    fi
}

# A Claude allowlist may hold aliases (sonnet) and platform IDs the catalog lacks.
# Only models known to need an explicit choice are refused there.
_octopus_allowlist_fallback_ok() {
    local model="$1" provider="$2"
    declare -f octo_model_automatic_target_allowed >/dev/null 2>&1 || return 1
    octo_model_automatic_target_allowed "$model" "$provider" && return 0
    case "$provider" in claude|claude-sdk) ;; *) return 1 ;; esac
    model="$(octo_claude_catalog_id "$model")"
    octo_model_automatic_target_allowed "$model" "$provider" && return 0
    [[ -n "$model" ]] && ! fable5_is_model "$model" &&
        ! is_known_model "$(octo_model_canonical_id "$model")"
}

_octopus_allowed_model_or_fallback() {
    local provider="$1"
    local model="$2"
    local fallback=""

    if fallback="$(validate_model_allowed "$provider" "$model")"; then
        printf '%s\n' "$model"
        return 0
    fi
    if [[ -z "$fallback" ]] || ! validate_model_name "$fallback"; then
        log ERROR "Invalid allowlist fallback model for $provider"
        return 1
    fi
    printf '%s\n' "$fallback"
}

# Extract the concrete model serialized by a generated provider command. The
# OpenCode commands use -m; other command shapes retain their fallback model.
octo_dispatch_command_model() {
    local command="${1:-}" fallback="${2:-}" resolved short_model_flag=""
    case "$command" in
        env\ OCTOPUS_CLAUDE_SDK_MODEL=*)
            resolved="${command#env OCTOPUS_CLAUDE_SDK_MODEL=}"
            printf '%s\n' "${resolved%% *}"
            return 0
            ;;
        opencode\ *|env\ OPENCODE_PURE=1\ opencode\ *) short_model_flag=-m ;;
    esac
    resolved="$(printf '%s\n' "$command" | awk -v short_flag="$short_model_flag" '
      { for (i = 1; i <= NF; i++) if (($i == "--model" || (short_flag != "" && $i == short_flag)) && i < NF) { print $(i + 1); exit } }
    ')"
    printf '%s\n' "${resolved:-$fallback}"
}

# Role-based tool policy is needed during command construction, including when
# dispatch.sh is sourced without the monolithic orchestrator.
get_tool_policy() {
    local role="${1:-}"
    case "$role" in
        researcher|ai-engineer|business-analyst|research-synthesizer|ux-researcher|advisor)
            echo "read_search" ;;
        implementer|developer|implementer-heavy|tdd-orchestrator|debugger|python-pro|typescript-pro|frontend-developer|devops-troubleshooter|deployment-engineer)
            echo "full" ;;
        code-reviewer|security-auditor|performance-engineer|test-automator)
            echo "read_exec" ;;
        synthesizer|orchestrator|context-manager|docs-architect|exec-communicator|academic-writer|product-writer)
            echo "read_communicate" ;;
        *) echo "read_search" ;;
    esac
}

# The bundled OpenAI-compatible helper has only two capability sets: a full
# file/shell tool loop or no tools. Collapse every constrained Octopus role to
# no-tools so read-only policy cannot become write-capable at this boundary.
octo_tool_loop_requires_no_tools() {
    local phase="${1:-}"
    local role="${2:-}"
    local role_policy

    [[ "$phase" == "review" ]] && return 0
    if [[ -n "$role" ]] && declare -f get_agent_readonly >/dev/null 2>&1 && \
       [[ "$(get_agent_readonly "$role")" == "true" ]]; then
        return 0
    fi

    role_policy="$(get_tool_policy "$role")"
    [[ "$role_policy" != "full" ]]
}

# Kimi Code's non-interactive mode cannot enforce a read-only tool boundary.
# Keep its eligibility fail-closed: a role must be explicitly write-capable,
# and persona frontmatter can still narrow an otherwise write-capable role.
octo_kimi_role_is_write_capable() {
    local role="${1:-}"
    [[ -n "$role" ]] || return 1
    if declare -f get_agent_readonly >/dev/null 2>&1 && \
       [[ "$(get_agent_readonly "$role")" == "true" ]]; then
        return 1
    fi
    case "$role" in
        implementer|tdd-orchestrator|debugger|python-pro|typescript-pro|frontend-developer)
            return 0 ;;
        *)
            return 1 ;;
    esac
}

# Build the provider launch command for a seat without starting its worker.
# Arguments: agent type, optional phase, optional role, optional prompt bytes.
# Print the command for the caller's argv parser. Return nonzero when model,
# provider, reasoning, advisor, or other launch-policy validation rejects it.
get_agent_command() {
    local agent_type="$1"
    local phase="${2:-}"
    local role="${3:-}"
    local prompt_bytes="${4:-0}"
    local model=""
    local agent_executor
    agent_executor="$(octo_agent_spec_executor "$agent_type")"
    # Allow swapping the claude binary (e.g. clarp = subscription-billed drop-in
    # for `claude -p`, instead of metered API). Default unchanged. May include
    # args (word-split downstream by read -ra), e.g. "clarp --strict-mcp-config".
    local _claude_bin="${OCTOPUS_CLAUDE_BIN:-claude}"
    # A Claude provider nested under a non-Claude host must not recursively load
    # user-scoped plugins/hooks. Unlike --bare, limiting setting sources keeps
    # OAuth/keychain authentication available.
    if [[ "${OCTOPUS_HOST:-standalone}" == "codex" ]]; then
        if [[ " $_claude_bin " != *" --setting-sources "* ]]; then
            _claude_bin="${_claude_bin} --setting-sources project,local"
        fi
    fi

    # Configurable sandbox mode (v7.13.1 - Issue #9)
    # Priority: OCTOPUS_CODEX_SANDBOX env var > default (workspace-write)
    # Valid values: workspace-write (default), danger-full-access, read-only
    local codex_sandbox="${OCTOPUS_CODEX_SANDBOX:-workspace-write}"

    # Security: reject values not in allowlist
    case "$codex_sandbox" in
        workspace-write|danger-full-access|read-only)
            ;;
        *)
            log "ERROR" "Invalid OCTOPUS_CODEX_SANDBOX value: '${codex_sandbox}'. Allowed: workspace-write, danger-full-access, read-only"
            log "ERROR" "Falling back to workspace-write for safety."
            codex_sandbox="workspace-write"
            ;;
    esac

    local sandbox_flag="--sandbox ${codex_sandbox}"

    # Spawned `claude --print` subprocesses have no interactive approver, so any
    # tool that would prompt is silently denied ("Read is blocked in the current
    # permission mode"). Pre-approve read tools for every role; write-capable
    # roles additionally accept edits (bug 260609). Comma-joined, no spaces —
    # downstream `read -ra` word-splits the command string.
    local claude_perm="--allowed-tools Read,Glob,Grep"
    case "$role" in
        implementer|developer)
            claude_perm="--permission-mode acceptEdits --allowed-tools Read,Glob,Grep,Edit,Write"
            ;;
    esac

    case "$agent_executor" in
        claude|claude-sonnet|claude-opus|claude-opus-fast|claude-opus-legacy)
            local advisor_fragment
            advisor_fragment="$(octo_claude_advisor_fragment "$agent_type")" || return 1
            claude_perm="${claude_perm}${advisor_fragment:+ ${advisor_fragment}}"
            ;;
    esac

    case "$agent_executor" in
        # v8.9.0: Spark, reasoning, and large-context variants share the
        # same command shape; only model resolution differs by agent type.
        codex|codex-standard|codex-max|codex-mini|codex-general|codex-spark|codex-reasoning|codex-large-context)
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                return 1
            fi
            if [[ "$agent_type" != *:* ]] && declare -f octo_frontier_maybe_escalate >/dev/null 2>&1; then
                model="$(octo_frontier_maybe_escalate codex "$model" "$role" "$agent_type" "$phase" "$prompt_bytes")"
            fi
            local reasoning_level reasoning_policy reasoning_fragment
            reasoning_level="$(octopus_resolve_reasoning_level codex "$phase" "$role" "$agent_type" "$model")" || return 1
            reasoning_policy="$(octopus_resolve_reasoning_policy codex "$phase" "$role")" || return 1
            reasoning_fragment="$(octopus_reasoning_cli_fragment codex "$reasoning_level" "$reasoning_policy")" || return 1
            _build_codex_exec_command "$model" "$sandbox_flag" "$reasoning_fragment"
            ;;
        # gemini* is a compatibility alias for stale saved workflows. It must
        # never invoke gemini-cli; all Google seats execute through AGY.
        gemini|gemini-fast|gemini-image|agy|agy-research|antigravity)
            if [[ "$agent_type" == *:* ]]; then
                if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                    return 1
                fi
                printf 'env OCTOPUS_AGY_MODEL=%q %s\n' "$model" \
                    "${PLUGIN_DIR}/scripts/helpers/agy-exec.sh"
                return 0
            fi
            echo "${PLUGIN_DIR}/scripts/helpers/agy-exec.sh"
            ;;
        codex-review)
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                return 1
            fi
            _octopus_require_codex_model_version "$model" || return 1
            # `codex exec review` has no --sandbox/--profile flag (unlike plain
            # `codex exec`), so it silently inherits sandbox_mode from the
            # user's ~/.codex/config.toml — OCTOPUS_CODEX_SANDBOX would not
            # constrain it otherwise. -c overrides the config value directly.
            #
            # The trailing `-` makes `codex exec review` read its custom review
            # instructions from stdin, which is where dispatch already pipes the
            # prompt. Without it codex exits 1 with "Specify --uncommitted,
            # --base, --commit, or provide custom review instructions", because
            # it sees no review target and no instructions argument.
            echo "codex exec review --model ${model} --skip-git-repo-check -c sandbox_mode=${codex_sandbox} -"
            ;;
        claude)
            local reasoning_level reasoning_policy reasoning_fragment
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                return 1
            fi
            _octopus_validate_exact_claude_dispatch_model "$model" "$role" "$agent_type" "$phase" "$prompt_bytes" || return 1
            model="$(_octopus_apply_nonexact_fable_input_gate "$model" "$agent_type" "$prompt_bytes")" || return 1
            reasoning_level="$(octopus_resolve_reasoning_level claude "$phase" "$role" "$agent_type" "$model")" || return 1
            # An Opus pin to Fable reaches this seat through the premium tier.
            if declare -f fable5_clamp_effort_for_model >/dev/null 2>&1; then
                reasoning_level="$(fable5_clamp_effort_for_model "$reasoning_level" "$model")" || return 1
            fi
            reasoning_policy="$(octopus_resolve_reasoning_policy claude "$phase" "$role")" || return 1
            reasoning_fragment="$(_octopus_claude_reasoning_fragment "$reasoning_level" "$reasoning_policy")" || return 1
            [[ "$agent_type" == *:* ]] || model="$(octo_claude_cli_id "$model")"
            echo "${_claude_bin}${_BARE_OPT} --print --model ${model} ${reasoning_fragment} ${claude_perm}" ;;
        claude-sonnet)
            local reasoning_level reasoning_policy reasoning_fragment
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                return 1
            fi
            _octopus_validate_exact_claude_dispatch_model "$model" "$role" "$agent_type" "$phase" "$prompt_bytes" || return 1
            model="$(_octopus_apply_nonexact_fable_input_gate "$model" "$agent_type" "$prompt_bytes")" || return 1
            reasoning_level="$(octopus_resolve_reasoning_level claude "$phase" "$role" "$agent_type" "$model")" || return 1
            if declare -f fable5_clamp_effort_for_model >/dev/null 2>&1; then
                reasoning_level="$(fable5_clamp_effort_for_model "$reasoning_level" "$model")" || return 1
            fi
            reasoning_policy="$(octopus_resolve_reasoning_policy claude "$phase" "$role")" || return 1
            reasoning_fragment="$(_octopus_claude_reasoning_fragment "$reasoning_level" "$reasoning_policy")" || return 1
            [[ "$agent_type" == *:* ]] || model="$(octo_claude_cli_id "$model")"
            echo "${_claude_bin}${_BARE_OPT} --print --model ${model} ${reasoning_fragment} ${claude_perm}" ;;
        claude-opus|claude-opus-fast)
            # Resolve a concrete model so current-host detection and user pins
            # remain visible on the wire instead of depending on a moving alias.
            # claude-opus-fast is a compatibility executor. Claude's spawned
            # --print CLI does not expose a documented --fast flag, so both
            # executors use the same validated standard command shape.
            local opus_effort="high"
            if declare -f get_effort_level >/dev/null 2>&1; then
                local opus_complexity="2"
                case "${phase:-}" in
                    tangle|develop|ink|deliver) opus_complexity="3" ;;
                esac
                opus_effort="$(get_effort_level "${phase:-unknown}" "$opus_complexity")"
                opus_effort="${opus_effort:-high}"
            elif [[ -n "${OCTOPUS_EFFORT_OVERRIDE:-}" ]]; then
                opus_effort="$OCTOPUS_EFFORT_OVERRIDE"
            fi
            local opus_model_flag
            if [[ "$agent_type" == *:* ]]; then
                opus_model_flag="$(get_agent_model "$agent_type" "$phase" "$role")" || return 1
                _octopus_validate_exact_claude_dispatch_model "$opus_model_flag" "$role" "$agent_type" "$phase" "$prompt_bytes" || return 1
            else
                opus_model_flag="$(opus_default_model)"
                # Selective Fable 5 escalation for judgment-class roles, before
                # the security reroute so a security dispatch can never end up
                # on Fable even if the allowlist is later widened. Exact seats
                # bypass escalation because changing their model breaks the pin.
                if declare -f fable5_resolve_dispatch_model >/dev/null 2>&1; then
                    local fable_decision fable_requested fable_reason
                    if ! fable_decision="$(fable5_resolve_dispatch_model "$opus_model_flag" "$role" "$agent_type" "$phase" "$prompt_bytes")"; then
                        log "ERROR" "Invalid Fable 5 input-gate configuration"
                        return 1
                    fi
                    fable_requested="$(jq -r '.requested_model' <<< "$fable_decision")"
                    opus_model_flag="$(jq -r '.resolved_model' <<< "$fable_decision")"
                    fable_reason="$(jq -r '.reason' <<< "$fable_decision")"
                    if [[ "${OCTOPUS_DISPATCH_PREVIEW:-false}" != "true" ]] && \
                       declare -f run_contract_record_event >/dev/null 2>&1; then
                        run_contract_record_event "routing.decision" \
                            "requested_model=$fable_requested" \
                            "resolved_model=$opus_model_flag" \
                            "reason=$fable_reason" "prompt_bytes=$prompt_bytes" \
                            "phase=${phase:-unknown}" "role=${role:-none}" >/dev/null 2>&1 || true
                    fi
                else
                    if declare -f fable5_maybe_escalate >/dev/null 2>&1; then
                        opus_model_flag="$(fable5_maybe_escalate "$opus_model_flag" "$role" "$agent_type" "$phase")"
                    fi
                    if declare -f fable5_maybe_reroute >/dev/null 2>&1; then
                        opus_model_flag="$(fable5_maybe_reroute "$opus_model_flag" "$role" "$agent_type" "$phase")"
                    fi
                fi
            fi
            # Clamp on the resolved model, so an escalated dispatch is clamped
            # while unrelated Opus 5 work in the same run keeps its effort.
            if declare -f fable5_clamp_effort_for_model >/dev/null 2>&1; then
                opus_effort="$(fable5_clamp_effort_for_model "$opus_effort" "$opus_model_flag")"
            fi
            if [[ "${SUPPORTS_XHIGH_EFFORT:-false}" != "true" ]]; then
                case "$opus_effort" in
                    xhigh|max)
                        log "WARN" "Claude effort ${opus_effort} is unavailable on this CLI; using high"
                        opus_effort="high"
                        ;;
                esac
            fi
            local opus_requested="$opus_model_flag"
            opus_model_flag="$(_octopus_allowed_model_or_fallback "claude" "$opus_model_flag")" || return 1
            if [[ "$opus_model_flag" != "$opus_requested" ]] && ! _octopus_allowlist_fallback_ok "$opus_model_flag" claude; then
                log "ERROR" "Restriction fallback '$opus_model_flag' requires an explicit model selection"
                return 1
            fi
            if ! validate_model_name "$opus_model_flag"; then
                log "ERROR" "Invalid resolved Claude Opus model: '${opus_model_flag}'"
                return 1
            fi
            case "$opus_effort" in
                low|medium|high|xhigh|max) ;;
                *)
                    log "ERROR" "Invalid resolved Claude effort: '${opus_effort}'"
                    return 1
                    ;;
            esac
            [[ "$agent_type" == *:* ]] || opus_model_flag="$(octo_claude_cli_id "$opus_model_flag")"
            local opus_reasoning_fragment=""
            opus_reasoning_fragment="$(_octopus_claude_reasoning_fragment "$opus_effort" best_effort)" || return 1
            echo "${_claude_bin}${_BARE_OPT} --print --model ${opus_model_flag}${opus_reasoning_fragment:+ ${opus_reasoning_fragment}} ${claude_perm}"
            ;;
        claude-opus-legacy) echo "${_claude_bin}${_BARE_OPT} --print --model claude-opus-4-6 ${claude_perm}" ;; # v9.23: explicit 4.6 opt-in
        openrouter)
            if [[ "$agent_type" == *:* ]]; then
                model="$(get_agent_model "$agent_type" "$phase" "$role")" || return 1
                echo "openrouter_execute_model ${model}"
            else
                echo "openrouter_execute"
            fi
            ;;                 # OpenRouter API (v4.8)
        orcarouter)
            if [[ "$agent_type" == *:* ]]; then
                model="$(get_agent_model "$agent_type" "$phase" "$role")" || return 1
                echo "orcarouter_execute_model ${model}"
            else
                echo "orcarouter_execute"
            fi
            ;;                 # OrcaRouter gateway (OpenAI-compatible)
        openrouter-glm5) echo "openrouter_execute_model z-ai/glm-5" ;;           # v8.11.0: GLM-5 via OpenRouter
        openrouter-kimi) echo "openrouter_execute_model moonshotai/kimi-k2.5" ;; # v8.11.0: Kimi K2.5 via OpenRouter
        openrouter-deepseek) echo "openrouter_execute_model deepseek/deepseek-v4-pro" ;;
        openai-compatible|openai-tools|openai-compatible-agent)  # Generic OpenAI-compatible tool-loop agent
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                return 1
            fi
            if ! validate_model_name "$model"; then
                log ERROR "Invalid OpenAI-compatible model name: ${model}"
                return 1
            fi
            if ! _octopus_is_safe_openai_compatible_dispatch_value "${PWD}"; then
                log ERROR "Invalid OpenAI-compatible cwd: ${PWD}"
                return 1
            fi
            local reasoning_level reasoning_policy reasoning_fragment runtime_config base_url api_key_env tool_fragment=""
            reasoning_level="$(octopus_resolve_reasoning_level openai-compatible-agent "$phase" "$role" "$agent_type" "$model" "$(octo_provider_canonical "$agent_executor")")" || return 1
            reasoning_policy="$(octopus_resolve_reasoning_policy openai-compatible-agent "$phase" "$role")" || return 1
            reasoning_fragment="$(octopus_reasoning_cli_fragment openai-compatible-agent "$reasoning_level" "$reasoning_policy")" || return 1
            runtime_config="$(_octopus_openai_compatible_runtime_config "$agent_type")" || return 1
            IFS=$'\t' read -r base_url api_key_env <<<"$runtime_config"
            # The helper cannot enforce Octopus's finer read-only tool classes.
            # Disable its model-controlled file/shell loop for every constrained
            # role, including review prompts that contain untrusted diffs.
            octo_tool_loop_requires_no_tools "$phase" "$role" && tool_fragment="--tool-policy none"
            echo "${PLUGIN_DIR}/scripts/helpers/openai-compatible-agent.py --provider generic --base-url ${base_url} --api-key-env ${api_key_env} --model ${model} ${reasoning_fragment} ${tool_fragment} --cwd ${PWD}"
            ;;
        atlascloud-agent)  # Atlas Cloud via the OpenAI-compatible tool-loop agent
            if [[ "$agent_type" == *:* ]]; then
                model="$(get_agent_model "$agent_type" "$phase" "$role")" || return 1
            else
                model="$(octo_atlascloud_model)" || {
                    log ERROR "Set ATLASCLOUD_MODEL, OCTOPUS_ATLASCLOUD_MODEL, or providers.json atlascloud.default"
                    return 1
                }
            fi
            if ! octo_atlascloud_model "$model" >/dev/null; then
                log ERROR "Invalid Atlas Cloud model name: ${model}"
                return 1
            fi
            local fallback
            fallback=$(validate_model_allowed "atlascloud" "$model")
            if [[ $? -ne 0 ]]; then
                if [[ -n "$fallback" ]]; then
                    if ! octo_atlascloud_model "$fallback" >/dev/null ||
                       ! octo_model_automatic_target_allowed "$fallback" atlascloud; then
                        log ERROR "Invalid Atlas Cloud fallback model name"
                        return 1
                    fi
                    model="$fallback"
                else
                    return 1
                fi
            fi
            if ! _octopus_is_safe_openai_compatible_dispatch_value "${PWD}"; then
                log ERROR "Invalid Atlas Cloud cwd: ${PWD}"
                return 1
            fi
            local atlas_tool_fragment=""
            octo_tool_loop_requires_no_tools "$phase" "$role" && atlas_tool_fragment="--tool-policy none"
            echo "${PLUGIN_DIR}/scripts/helpers/openai-compatible-agent.py --provider atlascloud --model ${model} ${atlas_tool_fragment} --cwd ${PWD}"
            ;;
        cheaperinference-agent)  # Cheaper Inference via the OpenAI-compatible tool-loop agent
            if [[ "$agent_type" == *:* ]]; then
                model="$(get_agent_model "$agent_type" "$phase" "$role")" || return 1
            else
                if ! model="$(octo_cheaperinference_model)"; then
                    log ERROR "CHEAPER_INFERENCE_MODEL, OCTOPUS_CHEAPERINFERENCE_MODEL, or providers.json cheaperinference.default is required"
                    return 1
                fi
            fi
            if ! octo_cheaperinference_model "$model" >/dev/null; then
                log ERROR "Invalid Cheaper Inference model name: ${model}"
                return 1
            fi
            local ci_fallback
            ci_fallback=$(validate_model_allowed "cheaperinference" "$model")
            if [[ $? -ne 0 ]]; then
                if [[ -n "$ci_fallback" ]]; then
                    if ! octo_cheaperinference_model "$ci_fallback" >/dev/null; then
                        log ERROR "Invalid Cheaper Inference fallback model name"
                        return 1
                    fi
                    if ! octo_model_automatic_target_allowed "$ci_fallback" cheaperinference; then
                        log ERROR "Cheaper Inference fallback requires an explicit model pin"
                        return 1
                    fi
                    model="$ci_fallback"
                else
                    return 1
                fi
            fi
            if ! _octopus_is_safe_openai_compatible_dispatch_value "${PWD}"; then
                log ERROR "Invalid Cheaper Inference cwd: ${PWD}"
                return 1
            fi
            local ci_tool_fragment=""
            octo_tool_loop_requires_no_tools "$phase" "$role" && ci_tool_fragment="--tool-policy none"
            echo "${PLUGIN_DIR}/scripts/helpers/openai-compatible-agent.py --provider cheaperinference --model ${model} ${ci_tool_fragment} --cwd ${PWD}"
            ;;
        uberllm-agent)  # UberLLM via the OpenAI-compatible tool-loop agent
            if [[ "$agent_type" == *:* ]]; then
                model="$(get_agent_model "$agent_type" "$phase" "$role")" || return 1
                local ull_exact_model="$model"
                model="$(octo_uberllm_effective_model "$ull_exact_model")" || return 1
                [[ "$model" == "$ull_exact_model" ]] || return 1
            else
                if ! model="$(octo_uberllm_effective_model)"; then
                    log ERROR "UBERLLM_MODEL, OCTOPUS_UBERLLM_MODEL, or providers.json uberllm.default is required"
                    return 1
                fi
            fi
            if ! _octopus_is_safe_openai_compatible_dispatch_value "${PWD}"; then
                log ERROR "Invalid UberLLM cwd: ${PWD}"
                return 1
            fi
            local ull_tool_fragment=""
            octo_tool_loop_requires_no_tools "$phase" "$role" && ull_tool_fragment="--tool-policy none"
            echo "${PLUGIN_DIR}/scripts/helpers/openai-compatible-agent.py --provider uberllm --base-url https://api.martllm.com/v1 --api-key-env UBERLLM_API_KEY --model ${model} ${ull_tool_fragment} --cwd ${PWD}"
            ;;
        trustedrouter-agent)  # TrustedRouter via the OpenAI-compatible tool-loop agent
            if [[ "$agent_type" == *:* ]]; then
                model="$(get_agent_model "$agent_type" "$phase" "$role")" || return 1
                local tr_exact_model="$model"
                model="$(octo_trustedrouter_effective_model "$tr_exact_model")" || return 1
                [[ "$model" == "$tr_exact_model" ]] || return 1
            else
                if ! model="$(resolve_octopus_model trustedrouter "$agent_type" "$phase" "$role")"; then
                    log ERROR "Set a TrustedRouter session model, environment pin, or providers.json default"
                    return 1
                fi
            fi
            if ! _octopus_is_safe_openai_compatible_dispatch_value "${PWD}"; then
                log ERROR "Invalid TrustedRouter cwd: ${PWD}"
                return 1
            fi
            local reasoning_level reasoning_policy reasoning_fragment tool_fragment=""
            reasoning_level="$(octopus_resolve_reasoning_level trustedrouter "$phase" "$role" "$agent_type" "$model")" || return 1
            reasoning_policy="$(octopus_resolve_reasoning_policy trustedrouter "$phase" "$role")" || return 1
            reasoning_fragment="$(octopus_reasoning_cli_fragment trustedrouter "$reasoning_level" "$reasoning_policy")" || return 1
            octo_tool_loop_requires_no_tools "$phase" "$role" && tool_fragment="--tool-policy none"
            echo "${PLUGIN_DIR}/scripts/helpers/openai-compatible-agent.py --provider trustedrouter --base-url https://api.trustedrouter.com/v1 --api-key-env TRUSTEDROUTER_API_KEY --model ${model} ${reasoning_fragment} ${tool_fragment} --cwd ${PWD}"
            ;;
        api-route-agent)  # API Route via the OpenAI-compatible tool-loop agent
            if [[ "$agent_type" == *:* ]]; then
                model="$(get_agent_model "$agent_type" "$phase" "$role")" || return 1
            else
                if ! model="$(octo_api_route_model)"; then
                    log ERROR "API_ROUTE_MODEL, OCTOPUS_API_ROUTE_MODEL, or providers.json api-route.default is required"
                    return 1
                fi
            fi
            if ! model="$(octo_api_route_effective_model "$model")"; then
                log ERROR "Invalid or disallowed API Route model or fallback"
                return 1
            fi
            if ! _octopus_is_safe_openai_compatible_dispatch_value "${PWD}"; then
                log ERROR "Invalid API Route cwd: ${PWD}"
                return 1
            fi
            local ci_tool_fragment=""
            octo_tool_loop_requires_no_tools "$phase" "$role" && ci_tool_fragment="--tool-policy none"
            echo "${PLUGIN_DIR}/scripts/helpers/openai-compatible-agent.py --provider api-route --model ${model} ${ci_tool_fragment} --cwd ${PWD}"
            ;;
        litellm-agent)  # LiteLLM via the OpenAI-compatible tool-loop agent
            if [[ "$agent_type" == *:* ]]; then
                model="$(get_agent_model "$agent_type" "$phase" "$role")" || return 1
            else
                if ! model="$(octo_litellm_model)"; then
                    log ERROR "LITELLM_MODEL, OCTOPUS_LITELLM_MODEL, or providers.json litellm.default is required"
                    return 1
                fi
            fi
            if ! model="$(octo_litellm_effective_model "$model")"; then
                log ERROR "Invalid or disallowed LiteLLM model or fallback"
                return 1
            fi
            if ! _octopus_is_safe_openai_compatible_dispatch_value "${PWD}"; then
                log ERROR "Invalid LiteLLM cwd: ${PWD}"
                return 1
            fi
            local litellm_base_url
            if ! litellm_base_url="$(octo_litellm_base_url)"; then
                log ERROR "Invalid LITELLM_BASE_URL: use HTTPS, or HTTP on localhost or 127.0.0.1, without credentials"
                return 1
            fi
            local ci_tool_fragment=""
            octo_tool_loop_requires_no_tools "$phase" "$role" && ci_tool_fragment="--tool-policy none"
            echo "${PLUGIN_DIR}/scripts/helpers/openai-compatible-agent.py --provider litellm --base-url ${litellm_base_url} --model ${model} ${ci_tool_fragment} --cwd ${PWD}"
            ;;
        perplexity|perplexity-fast)  # v8.24.0: Perplexity Sonar — web-grounded research (Issue #22)
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                return 1
            fi
            echo "perplexity_execute $model"
            ;;
        copilot|copilot-research)  # v9.9.0: GitHub Copilot CLI via helpers/copilot-exec.sh (Issue #198)
            # copilot's only non-interactive mode is `-p <text>` (argv), but the spawn
            # contract feeds the prompt via stdin. The shim bridges stdin -> -p so the
            # advisor does not open an interactive session and hang (silent drop).
            # -s: silent (no footer noise); --disable-builtin-mcps: skip MCP startup latency.
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                return 1
            fi
            echo "env OCTOPUS_COPILOT_MODEL=${model} ${PLUGIN_DIR}/scripts/helpers/copilot-exec.sh"
            ;;
        ollama|ollama-*)  # v9.9.0: Ollama local LLM — ollama run
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                return 1
            fi
            # Route through the guard shim instead of a bare `ollama run`: that
            # auto-pulls a missing model, so a provider-failure cascade could
            # silently kick off an unbounded multi-GB download. The shim refuses
            # to pull an absent model unless OCTOPUS_OLLAMA_ALLOW_PULL=true.
            echo "${PLUGIN_DIR}/scripts/helpers/ollama-run.sh $model"
            ;;
        qwen|qwen-research)  # v9.10.0: Qwen CLI — fork of Gemini CLI
            # oco-dar: NO_BROWSER=1 stops a stale token from hijacking the user's
            # browser into the OAuth device-flow. Pre-flight (qwen_is_usable) should
            # already gate this out; this is defense-in-depth if dispatch is reached.
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                return 1
            fi
            # OPENAI_COMPAT auth (OPENAI_API_KEY + OPENAI_BASE_URL) needs an explicit
            # --auth-type: the qwen CLI does not auto-detect it from env vars alone
            # in non-interactive mode (Issue #566).
            local qwen_auth_flag=""
            if declare -f qwen_auth_method >/dev/null 2>&1 && [[ "$(qwen_auth_method)" == "env:OPENAI_COMPAT" ]]; then
                qwen_auth_flag="--auth-type openai"
            fi
            # Pass any resolved ID, including a literal "default" pin.
            local qwen_model_flag=""
            if [[ -n "$model" ]]; then
                qwen_model_flag="-m ${model}"
            fi
            echo "env NODE_NO_WARNINGS=1 NO_BROWSER=1 qwen -o text --approval-mode yolo ${qwen_model_flag} ${qwen_auth_flag}"
            ;;
        grok|grok-research)  # xAI Grok CLI — headless single-turn via helpers/grok-exec.sh
            # Wire config/env model selection through to the shim (parity with codex/
            # gemini/qwen). get_agent_model reads providers.json + OCTOPUS_GROK_MODEL;
            # pass it via an env prefix so grok-exec.sh emits --model. Grok model ids are
            # single tokens (grok-4-fast, ...) so the prefix survives argv word-splitting.
            # Without this, providers.json model picks were silently ignored (the shim
            # only saw a shell-exported OCTOPUS_GROK_MODEL).
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then return 1; fi
            # Codex defaults to workspace-write and consultative calls even set
            # danger-full-access. Keep Grok advisory seats read-only; only grant
            # workspace to implementation roles/phases where Codex allows writes.
            local grok_default_sandbox="read-only" grok_sandbox grok_approve=1 grok_tool_policy="read-only"
            if [[ "$phase" == tangle || "$phase" == develop ]] && [[ "$codex_sandbox" != read-only ]]; then
                case "$role" in
                    implementer|developer|tdd-orchestrator|debugger|python-pro|typescript-pro|frontend-developer)
                        if [[ "$(get_agent_readonly "$role")" != true ]]; then
                            grok_default_sandbox="workspace"
                            grok_tool_policy="full"
                        fi
                        ;;
                esac
            fi
            grok_sandbox="${OCTOPUS_GROK_SANDBOX:-$grok_default_sandbox}"
            [[ "${OCTOPUS_GROK_APPROVE:-1}" == 0 ]] && grok_approve=0
            case "$grok_sandbox" in
                off|workspace|read-only|strict) ;;
                *)
                    if [[ "$grok_approve" == 1 ]]; then
                        log WARN "Invalid OCTOPUS_GROK_SANDBOX '$grok_sandbox'; using $grok_default_sandbox"
                    fi
                    grok_sandbox="$grok_default_sandbox"
                    ;;
            esac
            [[ "$grok_sandbox" != read-only ]] || grok_tool_policy="read-only"
            # Explicit prefixes survive provider-routing's env -i boundary.
            echo "env OCTOPUS_GROK_MODEL=${model:-default} OCTOPUS_GROK_APPROVE=${grok_approve} OCTOPUS_GROK_SANDBOX=${grok_sandbox} OCTOPUS_GROK_TOOL_POLICY=${grok_tool_policy} ${PLUGIN_DIR}/scripts/helpers/grok-exec.sh"
            ;;
        kimi|kimi-research)  # Moonshot Kimi Code CLI — headless single-turn via helpers/kimi-exec.sh
            # Kimi's non-interactive print mode auto-approves tool calls and has
            # no CLI permission allowlist. Prompt-only tool policies therefore
            # cannot make a review or research seat read-only.
            if [[ "$agent_type" == "kimi-research" || "$phase" == "review" ]] || \
               ! octo_kimi_role_is_write_capable "$role"; then
                log ERROR "Kimi Code cannot enforce a read-only tool policy; choose a sandboxed provider for role '${role:-unknown}'"
                return 1
            fi
            # Model wiring mirrors grok: get_agent_model reads providers.json +
            # OCTOPUS_KIMI_MODEL. Kimi aliases may contain whitespace, while all
            # command consumers split this legacy command string into argv. Hex
            # keeps the transport one inert token; kimi-exec.sh decodes it without
            # eval before adding the exact alias to its command array.
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then return 1; fi
            if [[ -n "$model" && "$model" != "default" ]]; then
                local model_hex
                model_hex="$(_octopus_hex_encode_kimi_model "$model")" || return 1
                echo "env OCTOPUS_KIMI_MODEL_HEX=${model_hex} ${PLUGIN_DIR}/scripts/helpers/kimi-exec.sh"
            else
                echo "${PLUGIN_DIR}/scripts/helpers/kimi-exec.sh"
            fi
            ;;
        anthropic-api)
            # This seat answers from supplied text. It cannot inspect files,
            # browse, run tests, or implement code through tools.
            case "$role" in
                planner|strategist|architect|researcher|synthesizer|reviewer|code-reviewer|security-reviewer) ;;
                *)
                    log ERROR "anthropic-api is text-only; role '${role:-unknown}' needs a tool-capable seat"
                    return 1
                    ;;
            esac
            model="$(get_agent_model "$agent_type" "$phase" "$role")" || return 1
            local api_effort api_thinking
            api_effort="$(octopus_resolve_reasoning_level anthropic-api "$phase" "$role" "$agent_type" "$model" anthropic-api high)" || return 1
            api_effort="${api_effort:-auto}"
            api_thinking="${OCTOPUS_ANTHROPIC_API_THINKING:-auto}"
            case "$model" in claude-sonnet-5-6|claude-sonnet-5-5|claude-opus-5-6|claude-opus-5-5) ;; *) log ERROR "anthropic-api requires Sonnet 5.6, Sonnet 5.5, Opus 5.6, or Opus 5.5"; return 1 ;; esac
            case "$api_effort" in auto|low|medium|high|xhigh|max) ;; *) log ERROR "anthropic-api requires auto, low, medium, high, xhigh, or max effort"; return 1 ;; esac
            case "$api_thinking" in auto|adaptive|between_tools) ;; *) log ERROR "Invalid anthropic-api thinking mode"; return 1 ;; esac
            if [[ "$api_thinking" == between_tools && ( "$model" != claude-sonnet-5-5 || "$api_effort" == auto || "$api_effort" == xhigh || "$api_effort" == max ) ]]; then
                log ERROR "between_tools requires Sonnet 5.5 at low, medium, or high effort"
                return 1
            fi
            printf '%q --model %s --effort %s --thinking %s\n' \
                "${PLUGIN_DIR}/scripts/helpers/anthropic-api-exec.sh" "$model" "$api_effort" "$api_thinking"
            ;;
        claude-sdk|claude-sdk-agent|claude-sdk-research)  # v9.50.0: Claude Agent SDK seat
            # Routes to helpers/claude-sdk-exec.sh when CLAUDE_SDK_API_KEY is set —
            # unlocks Opus 5 + 1M context independent of the host session. Model
            # wiring mirrors grok: env prefix so providers.json picks reach the shim.
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then return 1; fi
            _octopus_validate_exact_claude_dispatch_model "$model" "$role" "$agent_type" "$phase" "$prompt_bytes" || return 1
            model="$(_octopus_apply_nonexact_fable_input_gate "$model" "$agent_type" "$prompt_bytes")" || return 1
            # Name "default" too, or the helper would use another model.
            if [[ -n "$model" ]]; then
                if [[ "$agent_type" == *:* ]] && declare -f fable5_is_model >/dev/null 2>&1 && fable5_is_model "$model"; then
                    echo "env OCTOPUS_CLAUDE_SDK_MODEL=${model} OCTOPUS_FABLE5_NO_RETRY=1 ${PLUGIN_DIR}/scripts/helpers/claude-sdk-exec.sh"
                else
                    echo "env OCTOPUS_CLAUDE_SDK_MODEL=${model} ${PLUGIN_DIR}/scripts/helpers/claude-sdk-exec.sh"
                fi
            else
                echo "${PLUGIN_DIR}/scripts/helpers/claude-sdk-exec.sh"
            fi
            ;;
        commandcode|commandcode-research|commandcode-fast)
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                return 1
            fi
            local commandcode_mode="plan"
            case "$role" in
                implementer|developer) commandcode_mode="yolo" ;;
            esac
            # OCTOPUS_COMMANDCODE_PERMISSION_MODE env override (Issue #710),
            # matching the OCTOPUS_CODEX_SANDBOX precedent above: dispatch
            # always passes a positional arg to commandcode-exec.sh, so its
            # own env-var fallback is dead unless honoured here first.
            if [[ -n "${OCTOPUS_COMMANDCODE_PERMISSION_MODE:-}" ]]; then
                case "$OCTOPUS_COMMANDCODE_PERMISSION_MODE" in
                    plan|default|dont-ask|auto-accept|yolo)
                        commandcode_mode="$OCTOPUS_COMMANDCODE_PERMISSION_MODE"
                        ;;
                    *)
                        log "ERROR" "Invalid OCTOPUS_COMMANDCODE_PERMISSION_MODE value: '${OCTOPUS_COMMANDCODE_PERMISSION_MODE}'. Allowed: plan, default, dont-ask, auto-accept, yolo"
                        log "ERROR" "Falling back to role-derived default (${commandcode_mode})."
                        ;;
                esac
            fi
            echo "${PLUGIN_DIR}/scripts/helpers/commandcode-exec.sh ${model} ${commandcode_mode}"
            ;;
        cursor-agent)  # Cursor CLI (`agent`) — Cursor subscription models, default `auto`
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                return 1
            fi
            # `agent -p` has write and shell access, so seats are read-only
            # unless the role writes code: --mode ask, --mode plan, or --force.
            # Role table + OCTOPUS_CURSOR_AGENT_MODE override live in
            # lib/cursor-agent.sh (cursor_agent_resolve_mode), matching the
            # OCTOPUS_CODEX_SANDBOX / OCTOPUS_COMMANDCODE_PERMISSION_MODE precedent.
            local cursor_mode cursor_mode_flag
            cursor_mode="$(cursor_agent_resolve_mode "$role")"
            cursor_mode_flag="$(cursor_agent_mode_flag "$cursor_mode")"
            # NOTE: bare ${model} (no quotes) — downstream uses `read -ra` which
            # does NOT interpret quotes; literal " would be passed to --model.
            echo "agent --trust --output-format text${cursor_mode_flag:+ ${cursor_mode_flag}} --model ${model}"
            ;;
        vibe|vibe-research)  # Mistral Vibe — interactive CLI (model in ~/.vibe/config.toml)
            # Routed through helpers/vibe-exec.sh: vibe's -p only accepts the
            # prompt as argv (stdin yields "No prompt provided"), so the shim
            # reads stdin and re-passes it as `-p "<prompt>"`. Keeps spawn.sh's
            # uniform stdin contract intact (Issue #173).
            if [[ "$agent_type" == *:* ]]; then
                model="$(get_agent_model "$agent_type" "$phase" "$role")" || return 1
                echo "env OCTOPUS_VIBE_MODEL=${model} ${PLUGIN_DIR}/scripts/helpers/vibe-exec.sh --output text"
            else
                echo "${PLUGIN_DIR}/scripts/helpers/vibe-exec.sh --output text"
            fi
            ;;
        opencode|opencode-fast|opencode-research)  # v9.11.0: OpenCode CLI — multi-provider router
            if ! model=$(get_agent_model "$agent_type" "$phase" "$role"); then
                return 1
            fi
            # Uses default text output (ANSI stripped by caller) — consistent with other providers
            # --model flag uses provider/model format; we store bare name and map here
            local oc_model_flag=""
            if [[ -n "$model" && "$model" != "default" ]]; then
                oc_model_flag="-m ${model}"
            fi
            # OpenCode 1.x implements --pure by setting this environment
            # variable. Preserve its plugin-hang protection (#566) without
            # passing the removed global flag to OpenCode 2.x (#1172).
            local oc_major oc_standalone=""
            if [[ "${DRY_RUN:-false}" != true ]]; then
                declare -f _octo_opencode_cli_major >/dev/null 2>&1 || source "${_profile_lib_dir}/auth.sh" || return 1
                oc_major="$(_octo_opencode_cli_major)" || {
                    local oc_version_rc=$?
                    [[ "$oc_version_rc" -ne 125 ]] || return 125
                    log ERROR "OpenCode version unavailable; cannot select a safe server mode"
                    return "$oc_version_rc"
                }
                if [[ "$oc_major" == 2 ]]; then
                    # The private server shares SQLite credentials and session
                    # state. The bounded filesystem has no safe writable
                    # projection for that store yet; never select a shared
                    # server or hide saved logins behind an empty database.
                    if [[ "$phase" == tangle ]] &&
                       [[ "${OCTOPUS_TANGLE_EXECUTION_BOUNDARY:-false}" == true ||
                          "${OCTOPUS_TANGLE_WRITE_SCOPE_MODE:-strict}" == adaptive ]]; then
                        log ERROR "OpenCode 2.x bounded Tangle requires saved-login-preserving session storage; this dispatch is unavailable"
                        return 125
                    fi
                    oc_standalone="--standalone "
                fi
            fi
            echo "env OPENCODE_PURE=1 opencode run ${oc_standalone}${oc_model_flag}"
            ;;
        *) return 1 ;;
    esac
}

# v9.3.0: Per-role context budget proportions
# WHY: Prevents chatty agents from consuming all context while verifiers get starved
get_role_budget_proportion() {
    local role="$1"
    case "$role" in
        implementer|researcher|developer) echo "60" ;;
        planner|reviewer|architect)       echo "40" ;;
        verifier|synthesizer|release)     echo "25" ;;
        *)                                echo "100" ;; # no reduction for unknown roles
    esac
}

# Provider-aware context ceiling. OCTOPUS_CONTEXT_BUDGET remains the global
# fallback for compatibility; provider-specific env vars let higher-context CLIs
# opt in without inflating smaller providers.
get_provider_context_limit() {
    local agent_type="${1:-}"
    local phase="${2:-}" role="${3:-}"
    local provider executor registry_default model_env context_env
    local configured_limit transport_limit model_limit="" explicit_model model=""
    local transport_env="" transport_from_budget=false
    provider="$(octo_agent_spec_provider "$agent_type")"
    executor="$(octo_agent_spec_executor "$agent_type")"
    local default_budget="${OCTOPUS_CONTEXT_BUDGET:-12000}"

    case "$executor" in
        codex-large-context)
            configured_limit="${OCTOPUS_CODEX_LARGE_CONTEXT_BUDGET:-${default_budget}}"
            transport_limit="${OCTOPUS_CODEX_EFFECTIVE_CONTEXT_LIMIT:-1050000}"
            ;;
        anthropic-api)
            configured_limit="${OCTOPUS_ANTHROPIC_API_CONTEXT_BUDGET:-${default_budget}}"
            transport_limit="${OCTOPUS_ANTHROPIC_API_EFFECTIVE_CONTEXT_LIMIT:-1000000}"
            ;;
        claude-sdk*)
            configured_limit="${OCTOPUS_CLAUDE_SDK_CONTEXT_BUDGET:-1000000}"
            transport_limit="${OCTOPUS_CLAUDE_SDK_EFFECTIVE_CONTEXT_LIMIT:-1000000}"
            ;;
        claude-opus*|claude-sonnet|claude)
            configured_limit="${OCTOPUS_CLAUDE_CONTEXT_BUDGET:-${default_budget}}"
            transport_limit="${OCTOPUS_CLAUDE_EFFECTIVE_CONTEXT_LIMIT:-1000000}"
            ;;
        *)
            registry_default="$(octo_provider_context_tokens "$provider" 2>/dev/null || printf '%s' "$default_budget")"
            model_env="$(octo_provider_model_env "$provider" 2>/dev/null || true)"
            context_env="${model_env%_MODEL}_CONTEXT_BUDGET"
            transport_env="${model_env%_MODEL}_EFFECTIVE_CONTEXT_LIMIT"
            if [[ -n "$model_env" && -n "${!context_env:-}" ]]; then
                configured_limit="${!context_env}"
            elif [[ -n "${OCTOPUS_CONTEXT_BUDGET:-}" ]]; then
                configured_limit="$OCTOPUS_CONTEXT_BUDGET"
            else
                configured_limit="$registry_default"
            fi
            if [[ -n "$model_env" && -n "${!transport_env:-}" ]]; then
                transport_limit="${!transport_env}"
            else
                transport_limit="$configured_limit"
                transport_from_budget=true
            fi
            ;;
    esac

    # A refinement judge must read the complete frozen request, so the
    # ordinary workflow budget does not apply. Use the judge budget, still
    # bounded by the transport and the pinned model's catalog window. The
    # 200000-token default stays below the 272K-token threshold where some
    # models bill the whole request at a higher rate.
    if [[ "${OCTOPUS_REFINEMENT_JUDGE:-false}" == true ]]; then
        configured_limit="${OCTOPUS_REFINEMENT_CONTEXT_BUDGET:-200000}"
        [[ "$transport_from_budget" == true ]] && transport_limit="$configured_limit"
    fi

    configured_limit="$(octo_normalize_context_budget "$configured_limit" "configured context budget")" || return 2
    transport_limit="$(octo_normalize_context_budget "$transport_limit" "effective transport context limit")" || return 2

    explicit_model="$(octo_agent_spec_explicit_model "$agent_type" 2>/dev/null || true)"
    if [[ -n "$explicit_model" ]]; then
        model="$explicit_model"
    elif declare -f get_agent_model >/dev/null 2>&1; then
        model="$(get_agent_model "$agent_type" "$phase" "$role" 2>/dev/null || true)"
    fi
    if [[ -n "$model" ]] && declare -f is_known_model >/dev/null 2>&1 && is_known_model "$model"; then
        model_limit="$(get_model_capability "$model" context_k)000"
        model_limit="$(octo_normalize_context_budget "$model_limit" "model context limit")" || return 2
    fi

    local ceiling="$configured_limit"
    [[ "$transport_limit" -lt "$ceiling" ]] && ceiling="$transport_limit"
    if [[ -n "$model_limit" && "$model_limit" -lt "$ceiling" ]]; then
        ceiling="$model_limit"
    fi

    local output_reserve overhead_reserve available
    local default_output_reserve=1024
    [[ "$provider" == anthropic-api ]] && default_output_reserve="${OCTOPUS_ANTHROPIC_API_MAX_TOKENS:-8192}"
    output_reserve="$(octo_normalize_nonnegative_context_value "${OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS:-$default_output_reserve}" "output context reserve")" || return 2
    overhead_reserve="$(octo_normalize_nonnegative_context_value "${OCTOPUS_CONTEXT_OVERHEAD_TOKENS:-512}" "system and tool context reserve")" || return 2
    available=$((ceiling - output_reserve - overhead_reserve))
    if [[ "$available" -lt 1 ]]; then
        log ERROR "Invalid effective context budget: reserves consume the $ceiling-token context ceiling"
        return 2
    fi
    printf '%s\n' "$available"
}

# Normalize before Bash arithmetic. The maximum keeps the later four-character
# reporting estimate inside Bash's signed 64-bit integer range.
octo_normalize_context_budget() {
    local value="${1:-}" label="${2:-context budget}"
    local max_budget=2147483647
    local LC_ALL=C

    if [[ ! "$value" =~ ^[0-9]+$ ]]; then
        log ERROR "Invalid $label '$value': expected a positive decimal integer"
        return 2
    fi
    while [[ "${#value}" -gt 1 && "${value:0:1}" == "0" ]]; do
        value="${value:1}"
    done
    if [[ "$value" == "0" ]] ||
       [[ "${#value}" -gt "${#max_budget}" ]] ||
       { [[ "${#value}" -eq "${#max_budget}" ]] && [[ "$value" -gt "$max_budget" ]]; }; then
        log ERROR "Invalid $label '$1': expected 1..$max_budget"
        return 2
    fi

    printf '%s\n' "$value"
}

octo_normalize_nonnegative_context_value() {
    local value="${1:-}" label="${2:-context value}"
    local normalized
    if [[ "$value" == "0" || "$value" =~ ^0+$ ]]; then
        printf '0\n'
        return 0
    fi
    normalized="$(octo_normalize_context_budget "$value" "$label")" || return 2
    printf '%s\n' "$normalized"
}

# Sum ASCII at four bytes per token and non-ASCII at three UTF-8 bytes per
# token. Classify bytes in the C locale so the caller's locale cannot change
# admission. Pure ASCII stays fork-free; failed counts use the stricter rate.
octo_estimate_prompt_tokens() {
    local prompt="$1"
    local LC_ALL=C
    local bytes=${#prompt}
    if [[ "$prompt" != *[$'\200'-$'\377']* ]]; then
        printf '%s\n' $(((bytes + 3) / 4))
        return 0
    fi
    local ascii_bytes
    ascii_bytes="$(printf '%s' "$prompt" | LC_ALL=C tr -d '\200-\377' | wc -c | tr -d '[:space:]')" || ascii_bytes=0
    [[ "$ascii_bytes" =~ ^[0-9]+$ && "$ascii_bytes" -le "$bytes" ]] || ascii_bytes=0
    local non_ascii_bytes=$((bytes - ascii_bytes))
    # ceil(ascii / 4 + non_ascii / 3), computed over the common denominator 12.
    printf '%s\n' $(((ascii_bytes * 3 + non_ascii_bytes * 4 + 11) / 12))
}

octo_saturating_context_add() {
    local base
    base="$(octo_normalize_context_budget "${1:-}" "context budget base")" || return 2
    local increment
    increment="$(octo_normalize_nonnegative_context_value "${2:-}" "context budget increment")" || return 2
    local max_budget=2147483647

    if [[ "$base" -ge "$max_budget" || "$increment" -gt $((max_budget - base)) ]]; then
        printf '%s\n' "$max_budget"
    else
        printf '%s\n' "$((base + increment))"
    fi
}

octo_saturating_context_percent() {
    local target_budget
    target_budget="$(octo_normalize_context_budget "${1:-}" "context budget target")" || return 2
    local ratio
    ratio="$(octo_normalize_context_budget "${2:-}" "context budget ratio")" || return 2
    local max_budget=2147483647
    local whole remainder scaled remainder_scaled rounded

    [[ "$ratio" =~ ^[0-9]+$ && "$ratio" -ge 100 ]] || return 2

    whole=$((target_budget / 100))
    remainder=$((target_budget % 100))
    if [[ "$whole" -gt 0 && "$ratio" -gt $((max_budget / whole)) ]]; then
        printf '%s\n' "$max_budget"
        return 0
    fi

    scaled=$((whole * ratio))
    remainder_scaled=$((remainder * ratio))
    rounded=$(((remainder_scaled + 99) / 100))
    if [[ "$scaled" -gt $((max_budget - rounded)) ]]; then
        printf '%s\n' "$max_budget"
    else
        printf '%s\n' "$((scaled + rounded))"
    fi
}

octo_preflight_context_budget() {
    local target_budget
    target_budget="$(octo_normalize_context_budget "${1:-}" "target context budget")" || return 2
    local ratio="${OCTOPUS_PREFLIGHT_CONTEXT_BUDGET_RATIO:-125}"
    local additive="${OCTOPUS_PREFLIGHT_CONTEXT_BUDGET_ADDITIVE:-2048}"
    ratio="$(octo_normalize_context_budget "$ratio" "preflight context budget ratio")" || return 2
    [[ "$ratio" -ge 100 ]] || return 2
    additive="$(octo_normalize_nonnegative_context_value "$additive" "preflight context budget additive")" || return 2

    # Keep each derived value inside the same bounded range used by context
    # admission. Saturation preserves valid maximum-target configurations
    # without allowing arithmetic overflow or a later budget*4 wraparound.
    local max_budget=2147483647
    local by_ratio by_add
    by_ratio="$(octo_saturating_context_percent "$target_budget" "$ratio")" || return 2
    by_add="$(octo_saturating_context_add "$target_budget" "$additive")" || return 2
    [[ "$by_ratio" -gt 0 && "$by_ratio" -ge "$target_budget" && "$by_ratio" -le "$max_budget" ]] || return 2
    [[ "$by_add" -gt 0 && "$by_add" -ge "$target_budget" && "$by_add" -le "$max_budget" ]] || return 2
    if [[ "$by_ratio" -gt "$by_add" ]]; then
        printf '%s\n' "$by_ratio"
    else
        printf '%s\n' "$by_add"
    fi
}

octo_summary_trigger_budget() {
    local target_budget
    target_budget="$(octo_normalize_context_budget "${1:-}" "summary trigger context budget")" || return 2
    local ratio="${OCTOPUS_CONTEXT_SUMMARY_TRIGGER_RATIO:-110}"
    ratio="$(octo_normalize_context_budget "$ratio" "summary trigger ratio")" || return 2
    [[ "$ratio" -ge 100 ]] || return 2
    local max_budget=2147483647
    local trigger_budget
    trigger_budget="$(octo_saturating_context_percent "$target_budget" "$ratio")" || return 2
    [[ "$trigger_budget" -gt 0 && "$trigger_budget" -ge "$target_budget" && "$trigger_budget" -le "$max_budget" ]] || return 2
    printf '%s\n' "$trigger_budget"
}

octo_json_contract_block() {
    local prompt="${1:-}"
    local begin="[[OCTOPUS_TRUSTED_JSON_CONTRACT_BEGIN:${OCTOPUS_JSON_CONTRACT_NONCE}]]"
    local end="[[OCTOPUS_TRUSTED_JSON_CONTRACT_END:${OCTOPUS_JSON_CONTRACT_NONCE}]]"
    printf '%s\n' "$prompt" | awk -v begin="$begin" -v end="$end" '
        $0 == begin { starts++; if (starts != 1 || ends || capture) invalid = 1; capture = 1; next }
        $0 == end { ends++; if (ends != 1 || !capture) invalid = 1; capture = 0; next }
        capture { block = block $0 "\n" }
        END {
            if (invalid || capture || starts != ends) exit 2
            if (starts == 1) printf "%s", block
        }
    '
}

octo_without_json_contract_block() {
    local prompt="${1:-}"
    local begin="[[OCTOPUS_TRUSTED_JSON_CONTRACT_BEGIN:${OCTOPUS_JSON_CONTRACT_NONCE}]]"
    local end="[[OCTOPUS_TRUSTED_JSON_CONTRACT_END:${OCTOPUS_JSON_CONTRACT_NONCE}]]"
    printf '%s\n' "$prompt" | awk -v begin="$begin" -v end="$end" '
        $0 == begin { starts++; if (starts != 1 || ends || removing) invalid = 1; removing = 1; next }
        $0 == end { ends++; if (ends != 1 || !removing) invalid = 1; removing = 0; next }
        removing { next }
        { body = body $0 "\n" }
        END {
            if (invalid || removing || starts != ends) exit 2
            printf "%s", body
        }
    '
}

octo_summary_preserves_structure() {
    local original="$1" summary="$2" anchor protected_contract
    octo_json_contract_block "$summary" >/dev/null || return 1
    for anchor in 'Task:' 'Files:' 'Creates:' 'Reads:'; do
        if [[ "$original" == *"$anchor"* && "$summary" != *"$anchor"* ]]; then
            return 1
        fi
    done
    if [[ "$original" == *'[CODING]'* && "$summary" != *'[CODING]'* ]]; then
        return 1
    fi

    protected_contract="$(octo_json_contract_block "$original")" || return 1
    if [[ -n "$protected_contract" && "$summary" != *"$protected_contract"* ]]; then
        return 1
    fi
    return 0
}

octo_fit_prompt_preserving_json_contract() {
    local prompt="$1" original="$2" token_budget="$3" marker="$4"
    local protected_contract body suffix suffix_tokens contract_tokens body_budget fitted candidate candidate_tokens excess attempts=0

    token_budget="$(octo_normalize_context_budget "$token_budget" "protected prompt context budget")" || return 2
    protected_contract="$(octo_json_contract_block "$original")" || return 1
    if [[ -z "$protected_contract" ]]; then
        octo_fit_prompt_to_token_budget "$prompt" "$token_budget" "$marker"
        return $?
    fi

    # A machine-readable response contract is not summarizable. The exact
    # original block must survive provider dispatch; otherwise fail closed.
    [[ "$prompt" == *"$protected_contract"* ]] || return 1
    contract_tokens="$(octo_estimate_prompt_tokens "$protected_contract")"
    [[ "$contract_tokens" -le "$token_budget" ]] || return 1
    body="$(octo_without_json_contract_block "$prompt")" || return 1
    suffix=$'\n\n'"$protected_contract"
    suffix_tokens="$(octo_estimate_prompt_tokens "$suffix")"
    if [[ "$suffix_tokens" -ge "$token_budget" ]]; then
        printf '%s\n' "$protected_contract"
        return 0
    fi
    [[ "$suffix_tokens" -lt "$token_budget" ]] || return 1
    body_budget=$((token_budget - suffix_tokens))
    [[ "$body_budget" -gt 0 ]] || return 1

    while [[ "$attempts" -lt 8 && "$body_budget" -gt 0 ]]; do
        fitted="$(octo_fit_prompt_to_token_budget "$body" "$body_budget" "$marker")"
        candidate="${fitted}${suffix}"
        candidate_tokens="$(octo_estimate_prompt_tokens "$candidate")"
        if [[ "$candidate_tokens" -le "$token_budget" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
        excess=$((candidate_tokens - token_budget))
        body_budget=$((body_budget - excess - 1))
        attempts=$((attempts + 1))
    done
    return 1
}

octo_fit_and_validate_summary() {
    local original="$1"
    local summary="$2"
    local budget="$3"
    local fitted="$summary" fitted_tokens

    budget="$(octo_normalize_context_budget "$budget" "summary context budget")" || return 2

    # Fit first, then validate the exact candidate that will be dispatched.
    # JSON response contracts are reserved verbatim instead of being truncated.
    if [[ "$(octo_estimate_prompt_tokens "$fitted")" -gt "$budget" ]]; then
        fitted="$(octo_fit_prompt_preserving_json_contract "$fitted" "$original" "$budget" $'\n\n[... summarized output truncated to fit context budget (~'"$budget"$' tokens) ...]')" || return 1
    fi

    fitted_tokens="$(octo_estimate_prompt_tokens "$fitted")"
    [[ "$fitted_tokens" -le "$budget" ]] || return 1
    octo_summary_preserves_structure "$original" "$fitted" || return 1
    printf '%s\n' "$fitted"
}

octo_summarizer_feature_specs() {
    local config_file="${OCTOPUS_PROVIDERS_CONFIG:-${HOME}/.claude-octopus/config/providers.json}"
    [[ -f "$config_file" ]] || return 0
    command -v jq >/dev/null 2>&1 || return 0

    jq -r '
        (.routing.features.summarizer // [])
        | if type == "array" then .[] else empty end
        | select(type == "string" and length > 0)
    ' "$config_file" 2>/dev/null || true
}

_octo_summarizer_ensure_fallback_helpers() {
    local SCRIPT_DIR fallback_lib model_resolver_lib
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    if ! declare -f validate_model_name_for_provider >/dev/null 2>&1; then
        model_resolver_lib="$SCRIPT_DIR/model-resolver.sh"
        [[ -f "$model_resolver_lib" ]] && source "$model_resolver_lib" 2>/dev/null || true
    fi
    if ! declare -f octo_fallback_canonical_agent_spec >/dev/null 2>&1; then
        fallback_lib="$SCRIPT_DIR/fallback-chain.sh"
        [[ -f "$fallback_lib" ]] && source "$fallback_lib" 2>/dev/null || true
    fi
    declare -f validate_model_name_for_provider >/dev/null 2>&1 || return 1
    declare -f octo_fallback_canonical_agent_spec >/dev/null 2>&1 || return 1
}

octo_summarizer_candidates() {
    _octo_summarizer_ensure_fallback_helpers || return 1

    local raw spec seen="|"
    if [[ -n "${OCTOPUS_OVERSIZE_SUMMARIZER:-}" ]]; then
        if spec="$(octo_fallback_canonical_agent_spec "$OCTOPUS_OVERSIZE_SUMMARIZER" 2>/dev/null)"; then
            printf '%s\n' "$spec"
            seen+="$spec|"
        fi
    fi

    while IFS= read -r raw; do
        [[ -n "$raw" ]] || continue
        spec="$(octo_fallback_canonical_agent_spec "$raw" 2>/dev/null)" || continue
        [[ "$seen" == *"|$spec|"* ]] && continue
        if declare -f octo_fallback_admit_automatic_spec >/dev/null 2>&1; then
            octo_fallback_admit_automatic_spec "$spec" "" >/dev/null 2>&1 || continue
        fi
        seen+="$spec|"
        printf '%s\n' "$spec"
    done < <(octo_summarizer_feature_specs)
}

summarize_then_dispatch() {
    local prompt="$1"
    local role="${2:-}"
    local target_agent="${3:-unknown}"
    local budget="${4:-12000}"
    budget=$(octo_normalize_context_budget "$budget" "summarizer context budget") || return 2
    local char_budget=$((budget * 4))

    # Keep the summarizer request itself bounded; preserve both task framing and
    # tail-loaded instructions/diffs because provider CLIs often fail near ARG_MAX.
    local summary_input="$prompt"
    local protected_json_contract=""
    protected_json_contract="$(octo_json_contract_block "$prompt")" || return 1
    if [[ -n "$protected_json_contract" ]]; then
        summary_input="$(octo_without_json_contract_block "$summary_input")" || return 1
    fi
    local max_summary_input="${OCTOPUS_OVERSIZE_SUMMARY_INPUT_CHARS:-120000}"
    if [[ ${#summary_input} -gt $max_summary_input ]]; then
        local head_chars=$((max_summary_input / 2))
        local tail_chars=$((max_summary_input - head_chars))
        local tail_start=$((${#summary_input} - tail_chars))
        summary_input="${summary_input:0:$head_chars}

[... middle omitted before preflight summarization; original prompt was ${#prompt} chars ...]

${summary_input:$tail_start:$tail_chars}"
    fi

    # Keep the machine response contract outside the lossy input region. This
    # protects contracts that would otherwise straddle or disappear inside the
    # preflight head/tail cap.
    local protected_contract_instruction=""
    if [[ -n "$protected_json_contract" ]]; then
        protected_contract_instruction="
- copy the protected machine-readable output contract below verbatim into the condensed prompt; do not rewrite it as prose or legacy Markdown

Protected machine-readable output contract (verbatim):
${protected_json_contract}"
    fi

    local summary_prompt="Condense this oversized agent prompt before provider dispatch.

Target provider: ${target_agent}
Role: ${role:-none}
Target budget: about ${budget} tokens (${char_budget} chars)

Preserve:
- the user's exact objective and constraints
- file paths, commands, URLs, IDs, and quoted requirements
- acceptance criteria and verification instructions
- any explicit safety or permission limits${protected_contract_instruction}

Remove repetition, logs, duplicate context, and low-value boilerplate. Return only the condensed prompt.

Oversized prompt:
${summary_input}"

    local candidate summary canonical_target_agent fitted_summary preflight_budget
    _octo_summarizer_ensure_fallback_helpers || true
    canonical_target_agent="$target_agent"
    if canonical_target_agent="$(octo_fallback_canonical_agent_spec "$target_agent" 2>/dev/null)"; then
        :
    else
        canonical_target_agent="$target_agent"
    fi
    preflight_budget="$(octo_preflight_context_budget "$budget")" || return 2
    # Keep temporary dispatch overrides in a subshell. A failed provider,
    # rejected summary, or early return must not leak preflight state into the
    # caller's subsequent provider dispatch.
    (
        export OCTOPUS_OVERSIZE_STRATEGY=truncate
        export OCTOPUS_DEBUG="${OCTOPUS_DEBUG:-false}"
        export OCTOPUS_PREFLIGHT_CONTEXT_BUDGET="$preflight_budget"

        while IFS= read -r candidate; do
            [[ -n "$candidate" ]] || continue
            [[ "$candidate" == "$canonical_target_agent" ]] && continue
            if ! type run_agent_sync >/dev/null 2>&1; then
                break
            fi
            summary=$(run_agent_sync "$candidate" "$summary_prompt" 120 "synthesizer" "preflight" 2>/dev/null) || summary=""
            if [[ -n "$summary" && "$summary" != "Provider available" ]]; then
                if ! fitted_summary="$(octo_fit_and_validate_summary "$prompt" "$summary" "$budget")"; then
                    continue
                fi
                printf '%s\n' "$fitted_summary"
                exit 0
            fi
        done < <(octo_summarizer_candidates)
        exit 1
    )
}

octo_fit_prompt_to_char_budget() {
    local prompt="$1"
    local char_budget="$2"
    local marker="$3"
    local marker_chars prefix_chars

    [[ "$char_budget" =~ ^[0-9]+$ ]] || return 1
    if [[ ${#prompt} -le "$char_budget" ]]; then
        printf '%s\n' "$prompt"
        return 0
    fi

    marker_chars=${#marker}
    if [[ "$marker_chars" -ge "$char_budget" ]]; then
        printf '%s\n' "${prompt:0:$char_budget}"
        return 0
    fi
    prefix_chars=$((char_budget - marker_chars))
    printf '%s%s\n' "${prompt:0:$prefix_chars}" "$marker"
}

octo_fit_prompt_to_token_budget() {
    local prompt="$1" token_budget="$2" marker="$3"
    local prompt_tokens char_budget fitted fitted_tokens fitted_chars next_budget
    prompt_tokens="$(octo_estimate_prompt_tokens "$prompt")"
    if [[ "$prompt_tokens" -le "$token_budget" ]]; then
        printf '%s\n' "$prompt"
        return 0
    fi

    char_budget=$((token_budget * 4))
    if [[ ${#prompt} -gt 0 ]]; then
        next_budget=$((${#prompt} * token_budget / prompt_tokens))
        [[ "$next_budget" -lt "$char_budget" ]] && char_budget="$next_budget"
    fi
    [[ "$char_budget" -lt 1 ]] && char_budget=1

    local attempts=0
    while [[ "$attempts" -lt 8 ]]; do
        fitted="$(octo_fit_prompt_to_char_budget "$prompt" "$char_budget" "$marker")"
        fitted_tokens="$(octo_estimate_prompt_tokens "$fitted")"
        [[ "$fitted_tokens" -le "$token_budget" ]] && { printf '%s\n' "$fitted"; return 0; }
        fitted_chars=${#fitted}
        next_budget=$((fitted_chars * token_budget / fitted_tokens))
        [[ "$next_budget" -ge "$char_budget" ]] && next_budget=$((char_budget - 1))
        [[ "$next_budget" -lt 1 ]] && next_budget=1
        char_budget="$next_budget"
        attempts=$((attempts + 1))
    done

    # A one-character prefix can still exceed a one-token budget for an
    # unusually dense codepoint. An empty prompt is the only safe fallback.
    fitted="$(octo_fit_prompt_to_char_budget "$prompt" "$char_budget" "$marker")"
    fitted_tokens="$(octo_estimate_prompt_tokens "$fitted")"
    [[ "$fitted_tokens" -le "$token_budget" ]] && printf '%s\n' "$fitted" || printf '\n'
}

octo_context_budget_warning() {
    local message="$1"
    if type octo_notice_warn >/dev/null 2>&1; then
        octo_notice_warn "$message"
    else
        log WARN "$message"
    fi
}

enforce_context_budget() {
    local prompt="$1"
    local role="${2:-}"
    local agent_type="${3:-}"
    local phase="${4:-}"
    local seat_id="${5:-}"
    # Authenticate the envelope before budget fitting or lossy summarization.
    # An echoed duplicate must never replace the controller's real contract.
    if ! octo_json_contract_block "$prompt" >/dev/null; then
        log ERROR "Context budget: ambiguous or incomplete JSON contract envelope"
        return 78
    fi
    local budget provider_budget
    budget=$(get_provider_context_limit "$agent_type" "$phase" "$role")
    budget=$(octo_normalize_context_budget "$budget" "provider context budget") || return 2
    provider_budget="$budget"

    # A refinement judge's request is frozen and hashed. Routing may still
    # assign it a role, but no role share may shrink it, and the prompt must
    # never be summarized (an extra model call) or truncated. Refuse instead.
    local judge=false
    [[ "${OCTOPUS_REFINEMENT_JUDGE:-false}" == true ]] && judge=true

    # v9.3.0: Scale budget by role proportion
    if [[ -n "$role" && "$judge" == false ]]; then
        local proportion budget_whole budget_remainder
        proportion=$(get_role_budget_proportion "$role")
        if [[ "$phase" == "tangle" && "$role" == "architect" && -n "${OCTOPUS_TANGLE_ADEQUACY_CONTEXT_BUDGET_RATIO:-}" ]]; then
            local adequacy_ratio
            adequacy_ratio="$(octo_normalize_context_budget "$OCTOPUS_TANGLE_ADEQUACY_CONTEXT_BUDGET_RATIO" "Tangle adequacy context budget ratio")" || return 2
            [[ "$adequacy_ratio" -ge 40 && "$adequacy_ratio" -le 100 ]] || { log ERROR "Invalid Tangle adequacy context budget ratio: $adequacy_ratio (expected 40..100)"; return 2; }
            proportion="$adequacy_ratio"
        elif [[ "$phase" == "tangle" && "$role" == "researcher" && "${TANGLE_RECONSIDERATION_ACTIVE:-0}" == "1" && -n "${OCTOPUS_TANGLE_RECONSIDERATION_CONTEXT_BUDGET_RATIO:-}" ]]; then
            local reconsideration_ratio
            reconsideration_ratio="$(octo_normalize_context_budget "$OCTOPUS_TANGLE_RECONSIDERATION_CONTEXT_BUDGET_RATIO" "Tangle reconsideration context budget ratio")" || return 2
            [[ "$reconsideration_ratio" -ge 60 && "$reconsideration_ratio" -le 100 ]] || { log ERROR "Invalid Tangle reconsideration context budget ratio: $reconsideration_ratio (expected 60..100)"; return 2; }
            proportion="$reconsideration_ratio"
        fi
        budget_whole=$((budget / 100))
        budget_remainder=$((budget % 100))
        budget=$((budget_whole * proportion + budget_remainder * proportion / 100))
        if [[ "$budget" -lt 1 ]]; then
            log ERROR "Invalid effective context budget for role '$role': value rounds to zero"
            return 2
        fi
    fi

    # Preflight summarization must be able to read at least the effective
    # target budget. Bound the override by the summarizer provider input window.
    if [[ "$phase" == "preflight" && -n "${OCTOPUS_PREFLIGHT_CONTEXT_BUDGET:-}" ]]; then
        local requested_preflight_budget
        requested_preflight_budget="$(octo_normalize_context_budget "$OCTOPUS_PREFLIGHT_CONTEXT_BUDGET" "preflight context budget")" || return 2
        [[ "$requested_preflight_budget" -gt "$provider_budget" ]] && requested_preflight_budget="$provider_budget"
        [[ "$requested_preflight_budget" -gt "$budget" ]] && budget="$requested_preflight_budget"
    fi

    # Preserve the familiar four-character reporting boundary while admission
    # uses the token estimate (ASCII at 4 chars per token, non-ASCII bytes at 3).
    local char_budget=$((budget * 4))
    local estimated_tokens summary_trigger_budget strategy admission_limit
    estimated_tokens="$(octo_estimate_prompt_tokens "$prompt")"
    strategy="${OCTOPUS_OVERSIZE_STRATEGY:-summarize}"
    # Factory requires complete input without changing Embrace's review policy.
    if [[ "$judge" == true || "${OCTOPUS_FACTORY_MODE:-false}" == true ]]; then
        strategy=fail
    fi
    admission_limit="$budget"
    summary_trigger_budget="$budget"
    if [[ "$strategy" == "summarize" ]]; then
        summary_trigger_budget="$(octo_summary_trigger_budget "$budget")" || return 2
        admission_limit="$summary_trigger_budget"
        [[ "$admission_limit" -gt "$provider_budget" ]] && admission_limit="$provider_budget"
    fi

    if [[ "$estimated_tokens" -gt "$admission_limit" ]]; then
        local original_chars=${#prompt}
        local target="${agent_type:-unknown}"

        case "$strategy" in
            fail)
                log "ERROR" "Context budget: prompt for $target is ${original_chars} chars (~$estimated_tokens tokens); limit is $char_budget chars (~$budget tokens)"
                type record_oversize_event >/dev/null 2>&1 && record_oversize_event "$target" "$original_chars" "$original_chars" "failed" "$role" "$phase" "$budget" || true
                type write_agent_status >/dev/null 2>&1 && write_agent_status "$target" "failed" "$((original_chars / 4))" 0 "Prompt exceeded context budget" 0 "" "$role" "$seat_id" || true
                return 78
                ;;
            summarize)
                local summarized
                if summarized=$(summarize_then_dispatch "$prompt" "$role" "$target" "$budget") && [[ -n "$summarized" ]]; then
                    if ! summarized="$(octo_fit_and_validate_summary "$prompt" "$summarized" "$budget")"; then
                        log "DEBUG" "Context budget: rejected summary for $target because fitting removed a required structure anchor"
                        summarized=""
                    fi
                fi
                if [[ -n "$summarized" ]]; then
                    type record_oversize_event >/dev/null 2>&1 && record_oversize_event "$target" "$original_chars" "${#summarized}" "summarized" "$role" "$phase" "$budget" || true
                    octo_context_budget_warning "Context budget: summarized $target role=${role:-none} phase=${phase:-none} from ${original_chars} to ${#summarized} chars (budget=$budget tokens/$char_budget chars)"
                    octo_strip_json_contract_markers "$summarized" || return 78
                    return 0
                fi
                log "DEBUG" "Context budget: truncating prompt for $target from ${#prompt} to $char_budget chars (~$budget tokens)"
                local truncated
                if ! truncated=$(octo_fit_prompt_preserving_json_contract "$prompt" "$prompt" "$budget" $'\n\n[... truncated to fit context budget (~'"$budget"$' tokens) ...]'); then
                    log "ERROR" "Context budget: cannot fit protected JSON output contract for $target inside the effective budget"
                    return 78
                fi
                type record_oversize_event >/dev/null 2>&1 && record_oversize_event "$target" "$original_chars" "${#truncated}" "truncated" "$role" "$phase" "$budget" || true
                octo_context_budget_warning "Context budget: summarizer unavailable; truncated $target role=${role:-none} phase=${phase:-none} from ${original_chars} to ${#truncated} chars (budget=$budget tokens/$char_budget chars)"
                octo_strip_json_contract_markers "$truncated"
                ;;
            truncate|*)
                log "DEBUG" "Context budget: truncating prompt for $target from ${#prompt} to $char_budget chars (~$budget tokens)"
                local truncated
                if ! truncated=$(octo_fit_prompt_preserving_json_contract "$prompt" "$prompt" "$budget" $'\n\n[... truncated to fit context budget (~'"$budget"$' tokens) ...]'); then
                    log "ERROR" "Context budget: cannot fit protected JSON output contract for $target inside the effective budget"
                    return 78
                fi
                type record_oversize_event >/dev/null 2>&1 && record_oversize_event "$target" "$original_chars" "${#truncated}" "truncated" "$role" "$phase" "$budget" || true
                octo_context_budget_warning "Context budget: truncated $target role=${role:-none} phase=${phase:-none} from ${original_chars} to ${#truncated} chars (budget=$budget tokens/$char_budget chars)"
                octo_strip_json_contract_markers "$truncated"
                ;;
        esac
    else
        if [[ "$estimated_tokens" -gt "$budget" ]]; then
            log "DEBUG" "Context budget: admitting small oversize for ${agent_type:-unknown} role=${role:-none} phase=${phase:-none}: ${estimated_tokens} tokens vs budget ${budget} (summary trigger ${summary_trigger_budget})"
        fi
        octo_strip_json_contract_markers "$prompt"
    fi
}

# Get model for agent type with v3.0 unified precedence
get_agent_model() {
    local agent_type="$1"
    local phase="${2:-}"
    local role="${3:-}"
    local agent_executor
    agent_executor="$(octo_agent_spec_executor "$agent_type")"
    
    # Auto-migrate stale model names on first call when the routing helper is
    # part of the current harness. dispatch.sh is also sourced independently by
    # hooks and compatibility tests, where the migration helper is optional.
    if [[ "${OCTOPUS_MODEL_READ_ONLY:-false}" != "true" ]] && declare -F migrate_provider_config >/dev/null 2>&1; then
        migrate_provider_config
    fi

    # Determine base provider identity through the canonical registry. Prefix
    # aliases (including retired gemini-* IDs) are resolved there, so adding a
    # provider does not require another ordered case list in dispatch.
    local provider=""
    provider="$(octo_provider_canonical "$agent_executor" 2>/dev/null || true)"

    local resolved_model
    # A model-qualified agent spec (provider:model) is an explicit seat identity.
    # Preserve the literal model instead of collapsing back to the provider default.
    if [[ "$agent_type" == *:* ]]; then
        resolved_model="${agent_type#*:}"
        [[ -n "$resolved_model" ]] || { log ERROR "Empty model in agent spec: $agent_type"; return 1; }
        if ! validate_model_name_for_provider "$provider" "$resolved_model"; then
            log ERROR "Invalid explicit model '$resolved_model' for provider '$provider'"
            return 1
        fi
    elif ! resolved_model=$(resolve_octopus_model "$provider" "$agent_type" "$phase" "$role"); then
        return 1
    fi

    # v8.31.0: Apply model restriction service if configured
    if [[ -n "$provider" ]]; then
        local fallback=""
        if fallback=$(validate_model_allowed "$provider" "$resolved_model"); then
            :
        elif [[ "$agent_type" == *:* ]]; then
            log ERROR "Explicit model '$resolved_model' is blocked for provider '$provider'; refusing to substitute '$fallback'"
            return 1
        elif [[ -n "$fallback" ]]; then
            if ! validate_model_name "$fallback"; then
                log ERROR "Invalid fallback model name for $provider"
                return 1
            fi
            if [[ "$provider" == atlascloud ]] &&
               ! octo_atlascloud_model "$fallback" >/dev/null; then
                log ERROR "Invalid Atlas Cloud fallback model name"
                return 1
            fi
            if [[ "$provider" == cheaperinference ]] &&
               ! octo_cheaperinference_model "$fallback" >/dev/null; then
                log ERROR "Invalid Cheaper Inference fallback model name"
                return 1
            fi
            if [[ "$provider" == uberllm ]] &&
               ! octo_uberllm_model "$fallback" >/dev/null; then
                log ERROR "Invalid UberLLM fallback model name"
                return 1
            fi
            if [[ "$provider" == trustedrouter ]] &&
               ! octo_trustedrouter_model "$fallback" >/dev/null; then
                log ERROR "Invalid TrustedRouter fallback model name"
                return 1
            fi
            if [[ "$provider" == api-route ]] &&
               ! octo_api_route_model "$fallback" >/dev/null; then
                log ERROR "Invalid API Route fallback model name"
                return 1
            fi
            if [[ "$provider" == litellm ]] &&
               ! octo_litellm_model "$fallback" >/dev/null; then
                log ERROR "Invalid LiteLLM fallback model name"
                return 1
            fi
            if ! _octopus_allowlist_fallback_ok "$fallback" "$provider"; then
                log ERROR "Restriction fallback '$fallback' requires an explicit model selection"
                return 1
            fi
            echo "$fallback"
            return 0
        else
            return 1
        fi
    fi
    echo "$resolved_model"
}

# v8.31.0: Model restriction service — per-provider allowlists for cost/compliance control
# Set OCTOPUS_CODEX_ALLOWED_MODELS, OCTOPUS_AGY_ALLOWED_MODELS, etc. (comma-separated)
# Empty or unset = no restriction (all models allowed)
validate_model_allowed() {
    local provider="$1"
    local model="$2"
    local allowlist_var=""
    allowlist_var="$(octo_provider_model_allowlist_var "$provider" 2>/dev/null || true)"
    [[ -n "$allowlist_var" ]] || return 0

    local allowlist="${!allowlist_var:-}"
    [[ -z "$allowlist" ]] && return 0  # No allowlist = all allowed

    octo_model_in_allowlist "$model" "$allowlist" "$provider" && return 0

    log WARN "Model '$model' blocked by $allowlist_var (allowed: $allowlist)"
    # v8.49.0: Use capability-aware fallback instead of naive first-in-list
    local fallback=""
    # An allowlist written for 5.5 keeps the same family when the default is 5.6.
    local same_family=""
    [[ "$provider" != claude ]] || same_family="$(octo_claude_cli_id "$model")"
    if [[ "$same_family" == claude-*-5-6 ]] && octo_model_in_allowlist "${same_family%-6}-5" "$allowlist" claude; then
        fallback="${same_family%-6}-5"
    elif command -v find_capable_fallback &>/dev/null 2>&1; then
        # Try to find a model with matching capabilities that IS in the allowlist
        local capable
        capable=$(find_capable_fallback "$model" "$provider" 2>/dev/null) || true
        if octo_model_in_allowlist "$capable" "$allowlist" "$provider"; then
            fallback="$capable"
            log WARN "Capability-aware fallback: $fallback (matches blocked model's capabilities)"
        fi
    fi
    # Final fallback: the first allowed model that may be selected automatically,
    # else the first one, which callers refuse. A broken first entry yields nothing:
    # command substitution would strip its line break and make it look valid.
    if [[ -z "$fallback" ]]; then
        local candidate rest="$allowlist,"
        while [[ -n "$rest" ]]; do
            candidate="${rest%%,*}"
            rest="${rest#*,}"
            # Callers refuse a malformed name, so it must not hide a usable entry.
            # The agy check runs its CLI, so it stays with dispatch.
            if validate_model_name "$candidate" && _octopus_allowlist_fallback_ok "$candidate" "$provider" &&
                { [[ "$provider" == agy ]] || validate_model_name_for_provider "$provider" "$candidate"; }; then
                fallback="$candidate"
                break
            fi
        done
        [[ -n "$fallback" || "${allowlist%%,*}" == *$'\n'* ]] || fallback="${allowlist%%,*}"
        log WARN "Falling back to first allowed: ${fallback:-none}"
    fi
    echo "$fallback"
    return 1
}

apply_tool_policy() {
    local role="$1"
    local prompt="$2"
    local agent_name="${3:-}"   # v8.53.0: optional agent name for readonly check

    # Disabled by env var
    if [[ "${OCTOPUS_TOOL_POLICIES}" != "true" ]]; then
        printf '%s\n' "$prompt"
        return
    fi

    # v8.53.0: readonly: true in frontmatter takes precedence over role-based policy
    if [[ -n "$agent_name" ]]; then
        local is_readonly
        is_readonly=$(get_agent_readonly "$agent_name")
        if [[ "$is_readonly" == "true" ]]; then
            printf '%s\n' "TOOL POLICY (readonly: true): You MUST NOT use Write, Edit, or Bash for modifications. Only Read, Glob, Grep, WebSearch, and WebFetch are permitted.

${prompt}"
            return
        fi
    fi

    local policy
    policy=$(get_tool_policy "$role")

    local restriction=""
    case "$policy" in
        read_search)
            restriction="TOOL POLICY: You MUST NOT use Write, Edit, or Bash for modifications. Only Read, Glob, Grep, WebSearch, and WebFetch are permitted for this role."
            ;;
        read_exec)
            restriction="TOOL POLICY: You MUST NOT use Write or Edit. You may use Bash for read-only commands like running tests. Read, Glob, Grep are permitted."
            ;;
        read_communicate)
            restriction="TOOL POLICY: You MUST NOT use Write, Edit, or Bash. Only Read, Glob, and Grep are permitted for this role."
            ;;
        full)
            # No restrictions
            printf '%s\n' "$prompt"
            return
            ;;
    esac

    if [[ -n "$restriction" ]]; then
        printf '%s\n' "${restriction}

${prompt}"
    else
        printf '%s\n' "$prompt"
    fi
}

# Map namespaced council roles to their legacy persona/tool-policy semantics.
# Model/provider routing must keep the original namespaced role so council seats
# cannot inherit unrelated execution-role routes from routing.roles.
octo_persona_role() {
    case "${1:-}" in
        design-feasibility-reviewer) echo "implementer" ;;
        design-research-reviewer) echo "researcher" ;;
        design-code-reviewer) echo "code-reviewer" ;;
        design-synthesizer) echo "synthesizer" ;;
        implementation-logic-reviewer) echo "logic-reviewer" ;;
        implementation-security-reviewer) echo "security-reviewer" ;;
        implementation-architecture-reviewer) echo "arch-reviewer" ;;
        implementation-cve-reviewer) echo "cve-reviewer" ;;
        implementation-diversity-reviewer) echo "reviewer" ;;
        implementation-verifier|implementation-debater|implementation-synthesizer) echo "code-reviewer" ;;
        *) printf '%s\n' "${1:-}" ;;
    esac
}

# Apply persona instruction to a prompt
# Usage: apply_persona <role> <prompt> [skip_persona] [agent_name] [static_prefix_extra]
# Returns: Enhanced prompt with all static prefix sections placed strictly before **Task:**
apply_persona() {
    local role="$1"
    local prompt="$2"
    local skip_persona="${3:-false}"
    local agent_name="${4:-}"   # v8.53.0: optional agent name for readonly policy
    local static_prefix_extra="${5:-}"  # Optional static sections placed before **Task:** for prompt-cache alignment

    # Allow opt-out for backward compatibility
    if [[ "$skip_persona" == "true" || "$DISABLE_PERSONAS" == "true" ]]; then
        if [[ -n "$static_prefix_extra" ]]; then
            printf '%s\n\n---\n\n**Task:**\n%s\n' "$static_prefix_extra" "$prompt"
        else
            printf '%s\n' "$prompt"
        fi
        return
    fi

    local persona_role persona
    persona_role="$(octo_persona_role "$role")"
    persona=$(get_persona_instruction "$persona_role")

    if [[ -z "$persona" ]]; then
        if [[ -n "$static_prefix_extra" ]]; then
            local combined_no_persona
            combined_no_persona="${static_prefix_extra}

---

**Task:**
${prompt}"
            apply_tool_policy "$persona_role" "$combined_no_persona" "$agent_name"
        else
            apply_tool_policy "$persona_role" "$prompt" "$agent_name"
        fi
        return
    fi

    # Combine persona + static prefix sections strictly BEFORE **Task:**
    local static_block="$persona"
    if [[ -n "$static_prefix_extra" ]]; then
        static_block="${static_block}

---

${static_prefix_extra}"
    fi

    local combined
    combined=$(cat << EOF
$static_block

---

**Task:**
$prompt
EOF
)

    # v8.19.0: Apply tool policy RBAC (v8.53.0: pass agent_name for readonly check)
    combined=$(apply_tool_policy "$persona_role" "$combined" "$agent_name")

    printf '%s\n' "$combined"
}

# v8.53.0: Get readonly flag from agent persona frontmatter
# Returns "true" if the persona file has "readonly: true" in its YAML frontmatter.
# Falls back to user-scope agents dir (USER_AGENTS_DIR) if not in plugin personas.
# Parses only within --- frontmatter delimiters to avoid false positives in body content.
get_agent_readonly() {
    local agent_name="$1"
    local persona_file="${PLUGIN_DIR}/agents/personas/${agent_name}.md"

    if [[ ! -f "$persona_file" ]]; then
        persona_file="${USER_AGENTS_DIR:-${HOME}/.claude/agents}/${agent_name}.md"
    fi

    [[ ! -f "$persona_file" ]] && echo "false" && return

    # Extract only YAML frontmatter (between --- delimiters), then grep for readonly
    local val
    val=$(awk '
        BEGIN { in_fm=0; past_fm=0 }
        /^---$/ && !past_fm { in_fm=!in_fm; if (!in_fm) past_fm=1; next }
        in_fm && /^readonly:/ { print; exit }
    ' "$persona_file" | sed 's/readonly:[[:space:]]*//' | tr -d '"' | tr '[:upper:]' '[:lower:]')
    echo "${val:-false}"
}


# ── Extracted from orchestrate.sh ──
find_capable_fallback() {
    local blocked_model="$1"
    local provider="$2"

    # Get capabilities of the blocked model
    local catalog
    catalog=$(get_model_catalog "$blocked_model")
    local req_ctx req_tools req_images req_reasoning _prov _tier _status
    IFS='|' read -r req_ctx req_tools req_images req_reasoning _prov _tier _status <<< "$catalog"

    # Get all models for this provider, sorted by cost (cheapest first)
    local -a candidates=()
    case "$provider" in
        codex)
            candidates=(gpt-5.6-luna gpt-6.1-terra gpt-6.2-sol gpt-5.5 gpt-5.4-pro) ;;
        gemini|agy)
            candidates=(default) ;;
        claude)
            candidates=(claude-haiku-4.5 claude-sonnet-5 claude-opus-4.8 claude-opus-5) ;;
        openrouter)
            candidates=(z-ai/glm-5 moonshotai/kimi-k2.5 deepseek/deepseek-v4-pro deepseek/deepseek-r1-0528) ;;
        orcarouter)
            candidates=(anthropic/claude-haiku-4.5 anthropic/claude-sonnet-4.6) ;;
        perplexity)
            candidates=(sonar sonar-pro) ;;
        cursor-agent)
            candidates=(auto composer-2.5-fast composer-2.5 gpt-5.6-sol-high claude-sonnet-5-thinking-high) ;;
    esac

    for candidate in "${candidates[@]}"; do
        [[ "$candidate" == "$blocked_model" ]] && continue

        local c_catalog
        c_catalog=$(get_model_catalog "$candidate")
        local c_ctx c_tools c_images c_reasoning
        IFS='|' read -r c_ctx c_tools c_images c_reasoning _ _ _ <<< "$c_catalog"

        # Check capability match
        [[ "$req_ctx" =~ ^[0-9]+$ && "$c_ctx" =~ ^[0-9]+$ ]] || continue
        (( c_ctx < req_ctx )) && continue
        [[ "$req_tools" == "yes" && "$c_tools" != "yes" ]] && continue
        [[ "$req_images" == "yes" && "$c_images" != "yes" ]] && continue
        [[ "$req_reasoning" == "yes" && "$c_reasoning" != "yes" ]] && continue

        echo "$candidate"
        return 0
    done

    # No capable fallback found
    return 1
}
