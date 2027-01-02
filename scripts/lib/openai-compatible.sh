#!/usr/bin/env bash
# Source-safe helpers for OpenAI-compatible provider availability.

_openai_compatible_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
if ! declare -f _octo_value_has_nonwhitespace >/dev/null 2>&1; then
    source "${_openai_compatible_lib_dir}/auth.sh" 2>/dev/null || true
fi

openai_compatible_api_key_env() {
    echo "${OPENAI_COMPAT_API_KEY_ENV:-OPENAI_API_KEY}"
}

openai_compatible_api_key_value() {
    local compat_key_env
    compat_key_env="$(openai_compatible_api_key_env)"
    [[ "$compat_key_env" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || return 1
    printf '%s\n' "${!compat_key_env:-}"
}

openai_compatible_is_available() {
    local compat_key_value=""
    compat_key_value="$(openai_compatible_api_key_value 2>/dev/null || true)"
    _octo_value_has_nonwhitespace "${OPENAI_COMPAT_BASE_URL:-}" && \
        { _octo_value_has_nonwhitespace "${OPENAI_COMPAT_API_KEY:-}" || \
          _octo_value_has_nonwhitespace "$compat_key_value"; }
}

# Xindu has no built-in default. A pin must survive the allowlist unchanged.
octo_xindu_model() {
    local model config_file
    if [[ $# -gt 0 ]]; then
        model="$1"
    else
        model="${XINDU_MODEL:-${OCTOPUS_XINDU_MODEL:-}}"
        if [[ -z "$model" ]]; then
            config_file="${OCTOPUS_PROVIDERS_CONFIG:-${HOME}/.claude-octopus/config/providers.json}"
            [[ -f "$config_file" ]] || return 1
            model="$(jq -er '(.overrides.xindu // .providers.xindu.default)
                | select(type == "string" and (test("[\u0000-\u0020\u007f]") | not))' "$config_file" 2>/dev/null)" || return 1
            octo_model_automatic_target_allowed "$model" xindu || return 1
        fi
    fi
    [[ "$model" =~ ^[A-Za-z0-9][A-Za-z0-9._:/@-]*$ ]] || return 1
    [[ -z "${XINDU_ALLOWED_MODELS:-}" || ",$XINDU_ALLOWED_MODELS," == *",$model,"* ]] || return 1
    printf '%s\n' "$model"
}

# A qualified saved route can reference a configured capability or a literal ID.
octo_xindu_route_model() {
    local target="$1" config_data="$2" model
    if [[ "$target" == *:* ]] &&
       [[ "$(octo_provider_canonical "${target%%:*}" 2>/dev/null)" == xindu ]]; then
        target="${target#*:}"
    fi
    if [[ "$target" == *:* ]] && _octo_canonical_known_provider_name "${target%%:*}" >/dev/null; then
        return 1
    fi
    [[ "$target" =~ ^[A-Za-z0-9][A-Za-z0-9._:/@-]*$ ]] || return 1
    model=$(jq -r --arg target "$target" '
        .providers.xindu |
        (if .[$target] == null then .[$target + "_model"] else .[$target] end) |
        if . == null then empty
        elif type == "string" and length > 0 and (test("[\u0000-\u0020\u007f]") | not)
        then . else error("invalid Xindu capability model") end
    ' <<< "$config_data") || return 1
    if [[ -z "$model" ]]; then
        [[ "$target" != default ]] || return 1
        model="$target"
    fi
    octo_model_automatic_target_allowed "$model" xindu || return 1
    octo_xindu_model "$model"
}

octo_xindu_available() {
    if [[ -z "${XINDU_API_KEY:-}" ]] && declare -f resolve_provider_env >/dev/null 2>&1; then
        resolve_provider_env XINDU_API_KEY 2>/dev/null || true
    fi
    _octo_value_has_nonwhitespace "${XINDU_API_KEY:-}" || return 1
    if [[ $# -gt 0 ]]; then
        octo_xindu_model "$1" >/dev/null
        return $?
    fi

    # Match dispatch for unqualified seats, including configured tiers and
    # the first-round role used to admit explicit single-provider review.
    if ! declare -f resolve_octopus_model >/dev/null 2>&1; then
        source "${_openai_compatible_lib_dir}/model-resolver.sh" || return 1
    fi
    if [[ -n "${OCTOPUS_REVIEW_SINGLE_PROVIDER:-}" ]] &&
       [[ "$(octo_provider_canonical "$OCTOPUS_REVIEW_SINGLE_PROVIDER" 2>/dev/null)" == xindu ]]; then
        OCTOPUS_MODEL_READ_ONLY=true resolve_octopus_model xindu xindu-agent review general-reviewer >/dev/null
        return $?
    fi
    OCTOPUS_MODEL_READ_ONLY=true resolve_octopus_model xindu xindu-agent >/dev/null
}
