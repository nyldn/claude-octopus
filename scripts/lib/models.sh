#!/usr/bin/env bash
# lib/models.sh — Model catalog: metadata, capabilities, listing
# Extracted from orchestrate.sh (Wave 1). Pure data lookup, zero global deps.

[[ -n "${_OCTOPUS_MODELS_LOADED:-}" ]] && return 0
_OCTOPUS_MODELS_LOADED=true

# ═══════════════════════════════════════════════════════════════════════════════
# MODEL CATALOG (v8.49.0)
# Centralized metadata: context window, capabilities, provider, tier, status.
# Used by capability-aware fallbacks and health checks.
# Format: context_k|tools|images|reasoning|provider|tier|status
# ═══════════════════════════════════════════════════════════════════════════════

# Published snapshots share the base model's metadata and pricing. Match exact
# IDs so an unknown date or custom model keeps its own identity.
_octo_openai_snapshot_base() {
    case "$1" in
        gpt-5.4-2026-03-05|gpt-5.4-pro-2026-03-05) printf '%s\n' "${1%-2026-03-05}" ;;
        gpt-5.5-2026-04-23|gpt-5.5-pro-2026-04-23) printf '%s\n' "${1%-2026-04-23}" ;;
        *) printf '%s\n' "$1" ;;
    esac
}

# Get model capabilities metadata
# Returns: context_k|tools|images|reasoning|provider|tier|status
_octo_get_model_catalog_raw() {
    local model="$1"
    case "$model" in
        gpt-5.4-*-*-*|gpt-5.5-*-*-*) model="$(_octo_openai_snapshot_base "$model")" ;;
    esac
    case "$model" in
        # OpenAI GPT-6 and GPT-5.x. Context values describe API model limits;
        # dispatch applies the configured transport ceiling separately.
        gpt-6.3-astra)          echo "1050|yes|yes|yes|codex|premium|active" ;;
        gpt-6.2-astra)          echo "1050|yes|yes|yes|codex|premium|active" ;;
        gpt-6.2-sol)            echo "1050|yes|yes|yes|codex|standard|active" ;;
        gpt-6-astra)            echo "1050|yes|yes|yes|codex|premium|limited" ;;
        gpt-6.1-sol)            echo "1050|yes|yes|yes|codex|standard|active" ;;
        gpt-6.1-terra)          echo "1050|yes|yes|yes|codex|standard|active" ;;
        gpt-6-sol)              echo "1050|yes|yes|yes|codex|standard|active" ;;
        gpt-6-luna)             echo "1050|yes|yes|yes|codex|budget|active" ;;
        gpt-5.6|gpt-5.6-sol)    echo "1050|yes|yes|yes|codex|premium|legacy" ;; # Codex retires 2026-12-23
        gpt-5.6-terra)          echo "1050|yes|yes|yes|codex|standard|legacy" ;; # Codex retires 2026-12-23
        gpt-5.6-luna)           echo "1050|yes|yes|yes|codex|budget|active" ;;
        gpt-5.5)                echo "1050|yes|yes|yes|codex|premium|active" ;;
        gpt-5.5-pro)            echo "1050|yes|yes|yes|codex|premium|active" ;;
        gpt-5.4)                echo "1050|yes|yes|yes|codex|premium|active" ;;
        gpt-5.4-pro)            echo "1050|yes|yes|yes|codex|premium|active" ;;
        gpt-5.3-codex)          echo "400|yes|yes|no|codex|standard|active" ;;
        gpt-5.3-codex-spark)    echo "128|yes|no|no|codex|standard|legacy" ;; # Codex retired 2026-09-14
        gpt-5.2-codex)          echo "400|yes|yes|no|codex|standard|legacy" ;; # API shutdown 2026-07-23
        gpt-5.4-mini)           echo "400|yes|yes|yes|codex|budget|active" ;;
        gpt-5.1-codex-max)      echo "400|yes|yes|no|codex|standard|legacy" ;; # API shutdown 2026-07-23
        # Reasoning models
        o3)                     echo "200|yes|no|yes|codex|premium|legacy" ;; # API shutdown 2026-12-11
        o3-pro)                 echo "200|yes|no|yes|codex|premium|legacy" ;; # API shutdown 2026-12-11
        o3-mini)                echo "200|yes|no|yes|codex|budget|legacy" ;; # API shutdown 2026-10-23
        # Antigravity CLI (agy routes to the user's configured Antigravity default)
        agy/default|default)       echo "1000|yes|yes|no|agy|standard|active" ;;
        # GitHub Copilot CLI service-owned automatic model selection. Cursor CLI
        # shares the bare `auto` ID (its own service-side pick); pricing is
        # provider-aware so the cursor-agent route still bills as subscription.
        auto)                      echo "128|yes|no|no|copilot|standard|active" ;;
        # Claude
        claude-haiku-5-5)      echo "1000|yes|yes|yes|claude|budget|active" ;;
        claude-haiku-4.5)      echo "200|yes|yes|yes|claude|budget|active" ;;
        claude-sonnet-5-6)     echo "1000|yes|yes|yes|claude|standard|active" ;;
        claude-sonnet-5-5)     echo "1000|yes|yes|yes|claude|standard|active" ;;
        claude-sonnet-5)       echo "1000|yes|yes|yes|claude|standard|active" ;;
        claude-sonnet-4.6)      echo "1000|yes|yes|yes|claude|standard|active" ;;
        claude-fable-5-2)       echo "1000|yes|yes|yes|claude|premium|active" ;;
        claude-fable-5-1)       echo "1000|yes|yes|yes|claude|premium|active" ;;
        claude-fable-5)         echo "1000|yes|yes|yes|claude|premium|active" ;;  # v9.44: Mythos-class, opt-in via OCTOPUS_OPUS_MODEL
        claude-opus-5-6)        echo "1000|yes|yes|yes|claude|premium|active" ;;
        claude-opus-5-5)        echo "1000|yes|yes|yes|claude|premium|active" ;;
        claude-opus-5)          echo "1000|yes|yes|yes|claude|premium|active" ;;
        claude-opus-5-fast)     echo "1000|yes|yes|yes|claude|premium|active" ;;
        claude-opus-4.8)        echo "1000|yes|yes|yes|claude|premium|active" ;;
        claude-opus-4.7)        echo "1000|yes|yes|yes|claude|premium|legacy" ;;
        claude-opus-4.6)        echo "1000|yes|yes|yes|claude|premium|legacy" ;;
        claude-opus-4.8-fast)   echo "1000|yes|yes|yes|claude|premium|legacy" ;; # Removed 2026-11-30; cost label kept
        claude-opus-4.6-fast)   echo "200|yes|yes|yes|claude|premium|legacy" ;;
        # Cursor CLI (`agent`) — Cursor subscription catalog. Curated subset of
        # `agent models`; any other flat ID from that list is accepted as a pin.
        composer-2.5)                    echo "200|yes|no|no|cursor-agent|standard|active" ;;
        composer-2.5-fast)               echo "200|yes|no|no|cursor-agent|standard|active" ;;
        cursor-grok-4.6-high)            echo "200|yes|no|yes|cursor-agent|standard|active" ;;
        cursor-grok-4.6-xhigh)           echo "200|yes|no|yes|cursor-agent|premium|active" ;;
        gpt-5.6-sol-high)                echo "1000|yes|yes|yes|cursor-agent|premium|active" ;;
        gpt-5.6-luna-high)               echo "1000|yes|yes|yes|cursor-agent|budget|active" ;;
        claude-sonnet-5-thinking-high)   echo "1000|yes|yes|yes|cursor-agent|standard|active" ;;
        claude-opus-5-thinking-high)     echo "1000|yes|yes|yes|cursor-agent|premium|active" ;;
        gemini-3.7-flash-high)           echo "1000|yes|yes|yes|cursor-agent|budget|active" ;;
        # OpenRouter
        z-ai/glm-5)             echo "204|yes|no|no|openrouter|standard|active" ;;
        moonshotai/kimi-k2.5)   echo "262|yes|yes|no|openrouter|standard|active" ;;
        deepseek/deepseek-v4-pro)  echo "1000|yes|no|yes|openrouter|standard|active" ;;
        deepseek/deepseek-r1-0528) echo "164|yes|no|yes|openrouter|standard|legacy" ;;
        # OrcaRouter (gateway exposes anthropic/* namespace)
        anthropic/claude-sonnet-4.6) echo "1000|yes|yes|no|orcarouter|standard|active" ;;
        anthropic/claude-opus-4.8)   echo "1000|yes|yes|yes|orcarouter|premium|active" ;;
        anthropic/claude-haiku-4.5)  echo "200|yes|yes|yes|orcarouter|budget|active" ;;
        # OpenCode limits and capabilities: https://opencode.ai/inference/v1/models
        # Checked 2026-11-24; context_k is the provider context, not a CLI ceiling.
        opencode/deepseek-v4.1-flash-free) echo "200|yes|yes|yes|opencode|budget|active" ;;
        opencode/gpt-5.4)       echo "1050|yes|yes|yes|opencode|premium|active" ;;
        opencode/gpt-5.4-mini)  echo "400|yes|yes|yes|opencode|budget|active" ;;
        opencode/glm-5.3)       echo "1000|yes|no|yes|opencode|standard|active" ;;
        # Perplexity
        sonar-pro)              echo "128|no|no|no|perplexity|standard|active" ;;
        sonar)                  echo "128|no|no|no|perplexity|budget|active" ;;
        # Unknown
        *)                      echo "128|yes|no|no|unknown|standard|unknown" ;;
    esac
}

# Resolve policy identity without changing the provider-native model spelling
# used for transport. A provider-style qualifier (provider:model) and a gateway
# namespace (vendor/model) are removed only when the remaining ID is a
# catalogued model. Unknown custom IDs therefore remain byte-for-byte intact.
octo_model_canonical_id() {
    local model="${1:-}" candidate=""
    [[ -n "$model" ]] || return 1

    # OpenRouter routing suffixes select a provider for the same base model.
    # Other suffixes can change capabilities or pricing, so keep them intact.
    case "$model" in
        *:nitro|*:floor)
            if [[ -n "${model%:*}" ]] &&
               candidate="$(octo_model_canonical_id "${model%:*}")" &&
               [[ "$(_octo_get_model_catalog_raw "$candidate")" != *"|unknown" ]]; then
                model="$candidate"
            fi
            ;;
    esac

    if [[ "$model" == *:* ]]; then
        candidate="${model#*:}"
        if [[ "$(_octo_get_model_catalog_raw "$candidate")" != *"|unknown" ]] ||
           { [[ "$candidate" == */* ]] &&
             [[ "$(_octo_get_model_catalog_raw "${candidate##*/}")" != *"|unknown" ]]; }; then
            model="$candidate"
        fi
    fi

    if [[ "$model" == */* ]]; then
        candidate="${model##*/}"
        if [[ "$(_octo_get_model_catalog_raw "$candidate")" != *"|unknown" ]]; then
            model="$candidate"
        fi
    fi

    printf '%s\n' "$model"
}

# The catalog spells older Claude versions with a dot: claude-opus-4-8 is claude-opus-4.8.
octo_claude_catalog_id() {
    local model="${1:-}"
    if [[ "$model" =~ ^(claude-[a-z]+-[0-9]+)-([0-9].*)$ ]] &&
       is_known_model "${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"; then
        model="${BASH_REMATCH[1]}.${BASH_REMATCH[2]}"
    fi
    printf '%s\n' "$model"
}

# Share tariffs without changing the canonical identity used by routing.
octo_model_pricing_id() {
    local model
    model="$(octo_model_canonical_id "$1")" || return 1
    _octo_openai_snapshot_base "$model"
}

get_model_catalog() {
    local model raw
    model="${1:-}"
    [[ -n "$model" ]] || return 1

    # Transport-qualified catalog entries may intentionally override canonical
    # metadata, such as a gateway's own context or capability limits for an
    # anthropic/* ID. Preserve that transport contract for capability lookup while canonical policy,
    # pricing, and family checks continue to use octo_model_canonical_id().
    raw="$(_octo_get_model_catalog_raw "$model")"
    if [[ "$raw" != *"|unknown" ]]; then
        printf '%s\n' "$raw"
        return 0
    fi

    # Routing preferences keep the gateway's limits. Canonicalizing first
    # would discard a gateway override in favor of the native model record.
    case "$model" in
        *:nitro|*:floor)
            raw="$(_octo_get_model_catalog_raw "${model%:*}")"
            if [[ "$raw" != *"|unknown" ]]; then
                printf '%s\n' "$raw"
                return 0
            fi
            ;;
    esac

    model="$(octo_model_canonical_id "$model")" || return 1
    _octo_get_model_catalog_raw "$model"
}

# Return routing policy metadata separate from the fixed seven-field capability
# catalog so existing catalog consumers remain compatible.
# Format: selection_policy|auto_eligible|max_auto_dispatches|max_escalated_dispatches|availability
get_model_policy() {
    local model
    model="$(octo_model_canonical_id "$1")" || return 1
    case "$model" in
        gpt-5.4-*-*-*|gpt-5.5-*-*-*)
            if [[ "$model" != "$(_octo_openai_snapshot_base "$model")" ]]; then
                echo "explicit|no|0|0|general"
                return 0
            fi
            ;;
    esac
    case "$model" in
        claude-fable-5-2) echo "explicit|no|0|0|general" ;;
        claude-fable-5-1) echo "explicit|no|0|1|general" ;;
        claude-fable-5)   echo "explicit|no|0|0|general" ;;
        gpt-6.3-astra|gpt-6.2-astra) echo "explicit|no|0|0|general" ;;
        # Retired/shut-down models; existing pins stay explicit, never automatic.
        claude-opus-4.8-fast|claude-opus-4.6-fast|o3|o3-pro|o3-mini|gpt-5.2-codex|gpt-5.1-codex-max) echo "explicit|no|0|0|general" ;;
        gpt-6-astra)      echo "explicit|no|0|1|limited" ;;
        *)
            if [[ "$(get_model_catalog "$model")" == *"|unknown" ]]; then
                echo "explicit|no|0|0|unknown"
            else
                echo "automatic|yes|unlimited|unlimited|general"
            fi
            ;;
    esac
}

# Automatic selectors can use this policy gate before admitting a model. Explicit
# pins remain valid even when a model is ineligible for defaults or fallbacks.
octo_model_auto_eligible() {
    local policy
    policy="$(get_model_policy "$1")"
    [[ "$(printf '%s\n' "$policy" | cut -d'|' -f2)" == "yes" ]]
}

# Automatic config targets may be stored as either a bare model ID or a
# provider-qualified target. Apply policy to the model portion in both forms.
octo_model_automatic_target_allowed() {
    local target="${1:-}" provider="${2:-}" target_provider=""
    local model="$target"
    local symbolic_route=false
    [[ -n "$target" ]] || return 1

    if [[ "$target" == *:* ]] && declare -f octo_provider_canonical >/dev/null 2>&1; then
        target_provider="$(octo_provider_canonical "${target%%:*}" 2>/dev/null || true)"
        if [[ -n "$target_provider" ]]; then
            [[ -n "$provider" ]] || provider="$target_provider"
            model="${target#*:}"
            # Simple provider-qualified labels that are not known catalog models
            # are symbolic capability routes, not transport model IDs. Their
            # eventual configured model is admitted again after recursive resolution.
            [[ "$model" =~ ^[a-z][a-z0-9_]*$ ]] && symbolic_route=true
        fi
    fi
    model="$(octo_model_canonical_id "$model")" || return 1

    if is_known_model "$model"; then
        octo_model_auto_eligible "$model"
        return $?
    fi

    if [[ "$symbolic_route" == true ]]; then
        return 0
    fi

    # Unknown IDs fail closed unless the provider explicitly advertises a
    # dynamic/custom automatic catalog. This is separate from model-gateway:
    # cross-vendor routing and unknown-ID admission are different contracts.
    if [[ -n "$provider" ]] && declare -f octo_provider_has_capability >/dev/null 2>&1; then
        octo_provider_has_capability "$provider" custom-model-auto
        return $?
    fi
    return 1
}

# Check if a model is known in the catalog
is_known_model() {
    local model="$1"
    local catalog
    catalog=$(get_model_catalog "$model")
    local status="${catalog##*|}"
    [[ "$status" != "unknown" ]]
}

# Get a specific capability from the catalog
# Usage: get_model_capability <model> <field>
# Fields: context_k, tools, images, reasoning, provider, tier, status
get_model_capability() {
    local model="$1"
    local field="$2"
    local catalog
    catalog=$(get_model_catalog "$model")

    case "$field" in
        context_k) echo "$catalog" | cut -d'|' -f1 ;;
        tools)     echo "$catalog" | cut -d'|' -f2 ;;
        images)    echo "$catalog" | cut -d'|' -f3 ;;
        reasoning) echo "$catalog" | cut -d'|' -f4 ;;
        provider)  echo "$catalog" | cut -d'|' -f5 ;;
        tier)      echo "$catalog" | cut -d'|' -f6 ;;
        status)    echo "$catalog" | cut -d'|' -f7 ;;
    esac
}

# Classify a concrete model identity. Agent/provider specs belong to
# octo_agent_spec_model_family() in agent-spec.sh; keeping the two contracts
# separate prevents a provider alias from being mistaken for model evidence.
octo_model_family() {
    local model="${1:-}" prefix
    model="$(octo_model_canonical_id "$model" 2>/dev/null || printf '%s' "$model")"
    case "$model" in
        anthropic/*|*claude*) echo anthropic ;;
        minimaxai/*|minimax/*|*minimax*) echo minimax ;;
        deepseek/*|*deepseek*) echo deepseek ;;
        openai/*|gpt-*|o[0-9]*|*chatgpt*|codex*) echo openai ;;
        google/*|*gemini*|agy-*) echo google ;;
        qwen/*|alibaba/*|*qwen*) echo alibaba ;;
        moonshot/*|kimi-*|*kimi*) echo moonshot ;;
        x-ai/*|xai/*|*grok*) echo xai ;;
        composer*|cursor-agent*) echo cursor ;;
        mistralai/*|*mistral*) echo mistral ;;
        stealth/*) echo stealth ;;
        sonar*) echo perplexity ;;
        */*)
            prefix="${model%%/*}"
            [[ -n "$prefix" ]] && printf '%s\n' "$prefix" || printf 'unknown\n'
            ;;
        *) echo unknown ;;
    esac
}

# Print user-facing model IDs, one per line. Legacy pins can keep internal
# metadata without appearing in the model picker.
octo_model_ids() {
    cat <<'EOF'
gpt-6.3-astra
gpt-6.2-astra
gpt-6.2-sol
gpt-6-astra
gpt-6.1-sol
gpt-6.1-terra
gpt-6-sol
gpt-6-luna
gpt-5.6-luna
gpt-5.5
gpt-5.5-pro
gpt-5.4
gpt-5.4-pro
gpt-5.3-codex
gpt-5.4-mini
agy/default
auto
claude-haiku-5-5
claude-haiku-4.5
claude-sonnet-5-6
claude-sonnet-5-5
claude-sonnet-5
claude-sonnet-4.6
claude-fable-5-2
claude-fable-5-1
claude-fable-5
claude-opus-5-6
claude-opus-5-5
claude-opus-5
claude-opus-5-fast
claude-opus-4.8
claude-opus-4.7
claude-opus-4.6
composer-2.5
composer-2.5-fast
cursor-grok-4.6-high
cursor-grok-4.6-xhigh
gpt-5.6-sol-high
gpt-5.6-luna-high
claude-sonnet-5-thinking-high
claude-opus-5-thinking-high
gemini-3.7-flash-high
z-ai/glm-5
moonshotai/kimi-k2.5
deepseek/deepseek-v4-pro
deepseek/deepseek-r1-0528
opencode/deepseek-v4.1-flash-free
opencode/gpt-5.4
opencode/gpt-5.4-mini
opencode/glm-5.3
sonar-pro
sonar
EOF
}

# List all known models for a provider, optionally filtered by capability
# Usage: list_models [provider] [--tools] [--images] [--reasoning] [--tier budget|standard|premium]
# Note: calls get_model_pricing() which remains in orchestrate.sh or lib/cost-tracking.sh
list_models() {
    local filter_provider="${1:-}"
    shift || true
    local require_tools="" require_images="" require_reasoning="" require_tier=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --tools) require_tools="yes" ;;
            --images) require_images="yes" ;;
            --reasoning) require_reasoning="yes" ;;
            --tier) require_tier="${2:-}"; shift ;;
        esac
        shift
    done

    local model
    while IFS= read -r model; do
        [[ -n "$model" ]] || continue
        local catalog
        catalog=$(get_model_catalog "$model")
        local ctx tools images reasoning provider tier status
        IFS='|' read -r ctx tools images reasoning provider tier status <<< "$catalog"

        # Apply filters
        [[ -n "$filter_provider" && "$provider" != "$filter_provider" ]] && continue
        [[ -n "$require_tools" && "$tools" != "yes" ]] && continue
        [[ -n "$require_images" && "$images" != "yes" ]] && continue
        [[ -n "$require_reasoning" && "$reasoning" != "yes" ]] && continue
        [[ -n "$require_tier" && "$tier" != "$require_tier" ]] && continue

        local pricing policy selection
        pricing=$(get_model_pricing "$model")
        policy=$(get_model_policy "$model")
        selection="${policy%%|*}"
        local in_price="${pricing%%:*}"
        local out_price="${pricing##*:}"
        printf "%-25s %5sK  tools=%-3s img=%-3s rsn=%-3s  \$%s/\$%s MTok  [%s; %s]\n" \
            "$model" "$ctx" "$tools" "$images" "$reasoning" "$in_price" "$out_price" "$tier" "$selection"
    done < <(octo_model_ids)
}
