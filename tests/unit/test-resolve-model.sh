#!/usr/bin/env bash
set -euo pipefail

suite_path=${BASH_SOURCE[0]}
orig_pwd=$(pwd -P)
case $suite_path in
    /*) ;;
    *) suite_path=$orig_pwd/$suite_path ;;
esac
SUITE_DIR=$(CDPATH='' cd -P -- "${suite_path%/*}" && pwd -P)

# shellcheck source=tests/helpers/c3b-group-supervisor.sh
source "$SUITE_DIR/../helpers/c3b-group-supervisor.sh"

if [[ ${1:-} != --group ]]; then
    c3b_run_groups "$suite_path" \
        resolve-model \
        frontier-model-policy \
        model-config-role-routing \
        tier-reasoning
    exit
fi

c3b_enter_group "$@"
group_name=$2
shift 3

case $group_name in
resolve-model)
# Test: resolve_octopus_model (v3.0 refactor)

set -eo pipefail

SCRIPT_DIR="$SUITE_DIR"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "resolve_octopus_model (v3.0 refactor)"

PLUGIN_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
ORCHESTRATE_SH="${PLUGIN_DIR}/scripts/orchestrate.sh"


echo "Testing resolve_octopus_model (v3.0)"
echo "======================================"

# Mock Workspace and config for testing
export CLAUDE_OCTOPUS_WORKSPACE="$TMPDIR/model-workspace"
rm -rf "$CLAUDE_OCTOPUS_WORKSPACE"
mkdir -p "$CLAUDE_OCTOPUS_WORKSPACE/.claude-octopus/config"
CONFIG_FILE="$CLAUDE_OCTOPUS_WORKSPACE/.claude-octopus/config/providers.json"

# Mock HOME so it picks up our config
export HOME_ORIG="$HOME"
export HOME="$CLAUDE_OCTOPUS_WORKSPACE"

# Mock log function
log() { :; }
export -f log

# Source only the minimal files needed for resolve_octopus_model.
# Sourcing the full orchestrate.sh can hang on VPS environments due to
# provider detection, version checks, and heavy initialization code.
export CLAUDE_PLUGIN_ROOT="$PLUGIN_DIR"
export CLAUDE_CODE_SESSION=""
export SUPPORTS_OPUS_4_7="${SUPPORTS_OPUS_4_7:-false}"
source "${PLUGIN_DIR}/scripts/lib/model-resolver.sh"

assert_eq() {
    local actual="$1"
    local expected="$2"
    local desc="$3"
    test_case "$desc"
    if [[ "$actual" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected=[$expected] got=[$actual]"
        return 0
    fi
}

logged_load_error=""
log() { logged_load_error="$1:$2"; }
_model_resolver_load_error "catalog unavailable"
assert_eq "$logged_load_error" "ERROR:catalog unavailable" "Load failures use the project logger when available"
unset -f log
fallback_load_error="$(_model_resolver_load_error "catalog unavailable" 2>&1)"
assert_eq "$fallback_load_error" "model-resolver: catalog unavailable" "Load failures retain a bootstrap stderr fallback"
log() { :; }
export -f log

# Clear model resolution caches (in-memory + persistent file)
# Must be called between tests that change env vars or config files
clear_model_cache() {
    # Clear all in-memory cache variables
    for var in $(compgen -v | grep '^_OCTO_MODEL_CACHE_'); do
        unset "$var" 2>/dev/null || true
    done
    # Clear persistent file cache
    rm -f "$TMPDIR"/octo-model-cache-*.json 2>/dev/null || true
}

# Test 1: Hard-coded defaults
clear_model_cache
assert_eq "$(resolve_octopus_model "codex" "codex")" "gpt-6.2-sol" "Default codex"
clear_model_cache
assert_eq "$(resolve_octopus_model "agy" "agy")" "default" "Default Antigravity"
clear_model_cache
assert_eq "$(resolve_octopus_model "gemini" "gemini")" "default" "Legacy Gemini ID resolves through Antigravity"

# Test 2: Env var overrides
clear_model_cache
export OCTOPUS_CODEX_MODEL="env-model"
assert_eq "$(resolve_octopus_model "codex" "codex")" "env-model" "Env var override"
unset OCTOPUS_CODEX_MODEL

# Test 3: Config file defaults (v3.0)
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": { "default": "gpt-6.1-terra" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex")" "gpt-6.1-terra" "Config file default"

test_case "explicit-only models are rejected from memory and persistent caches"
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "codex": { "default": "gpt-6.2-sol" } }
}
EOF
cache_seed_output="$CLAUDE_OCTOPUS_WORKSPACE/cache-seed.out"
resolve_octopus_model codex codex > "$cache_seed_output"
cache_var="$(compgen -v | grep '^_OCTO_MODEL_CACHE_MC_V4_codex_A_codex_' | head -1)"
memory_result=""
persistent_result=""
if [[ -n "$cache_var" ]]; then
    printf -v "$cache_var" '%s' gpt-6-astra
    memory_result="$(resolve_octopus_model codex codex)"
    unset "$cache_var"

    persistent_cache="$(octo_model_cache_file)"
    cache_key="${cache_var#_OCTO_MODEL_CACHE_}"
    jq --arg key "$cache_key" --arg model gpt-6-astra \
        '.[$key] = $model' "$persistent_cache" > "${persistent_cache}.tmp" &&
        mv "${persistent_cache}.tmp" "$persistent_cache"
    persistent_result="$(resolve_octopus_model codex codex)"
fi
if [[ "$memory_result" == gpt-6.2-sol && "$persistent_result" == gpt-6.2-sol ]]; then
    test_pass
else
    test_fail "cache policy mismatch: memory=[$memory_result] persistent=[$persistent_result]"
fi

# Explicit-only frontier models must not become routine defaults, even if a
# providers.json file was hand-edited. Environment pins and exact seats remain valid.
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "codex": { "default": "gpt-6-astra" } }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex")" "gpt-6.2-sol" "Explicit-only Astra is rejected as config default"
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "codex": { "default": "gpt-6.3-astra" } }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex")" "gpt-6.2-sol" "Explicit-only GPT-6.3 Astra is rejected as config default"
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "overrides": { "codex": "gpt-6-astra" },
  "providers": { "codex": { "default": "gpt-6.2-sol" } }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex")" "gpt-6.2-sol" "Persistent Astra override is rejected"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": {
      "default": "gpt-6.2-sol",
      "frontier": "gpt-6-astra",
      "roles": { "reviewer": "gpt-6-astra" }
    }
  },
  "cost_mode": "premium",
  "tiers": { "premium": { "codex": "gpt-6-astra" } }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex-frontier")" "gpt-6.2-sol" "Explicit-only Astra is rejected as capability mapping"
clear_model_cache
assert_eq "$(resolve_octopus_model "codex" "codex" "review" "reviewer")" "gpt-6.2-sol" "Explicit-only Astra is rejected as provider-role default"
clear_model_cache
assert_eq "$(resolve_octopus_model "codex" "codex")" "gpt-6.2-sol" "Explicit-only Astra is rejected as cost-tier mapping"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "codex": { "default": "gpt-6.2-sol" } },
  "cost_mode": "premium",
  "tiers": { "premium": { "codex": "codex:gpt-6-astra" } }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex")" "gpt-6.2-sol" "Provider-qualified Astra is rejected as cost-tier mapping"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "codex": { "default": "gpt-6.2-sol" } },
  "cost_mode": "premium",
  "tiers": { "premium": { "codex": "codex:gpt-6.1-terra" } }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex")" "gpt-6.1-terra" "Same-provider qualified tier target resolves to its bare model"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "codex": { "default": "gpt-6.2-sol" } },
  "cost_mode": "premium",
  "tiers": { "premium": { "codex": "claude:claude-sonnet-5" } }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex")" "gpt-6.2-sol" "Cross-provider qualified tier target is rejected"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "codex": { "default": "gpt-6.2-sol" } },
  "routing": { "phases": { "review": "gpt-6-astra" } }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex" "review")" "gpt-6.2-sol" "Explicit-only Astra is rejected as persistent phase route"

# Test 4: Capability mapping
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": { "default": "gpt-6.1-terra", "spark": "gpt-5.6-luna" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex-spark")" "gpt-5.6-luna" "Capability mapping"

# Test 4b: providers.codex.reasoning is a model slot; an effort object there is never a model
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": { "default": "gpt-6.2-sol", "reasoning": "gpt-6.1-terra", "reasoning_effort": "medium" }
  },
  "routing": { "phases": { "security": "codex:reasoning" } }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex-reasoning")" "gpt-6.1-terra" "reasoning stays the codex model slot beside reasoning_effort"
clear_model_cache
assert_eq "$(resolve_octopus_model "codex" "codex" "security")" "gpt-6.1-terra" "Security phase route resolves the reasoning model slot"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": { "default": "gpt-6.1-terra", "reasoning": { "default": "medium", "policy": "best_effort" } }
  },
  "routing": { "phases": { "security": "codex:reasoning" } }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex-reasoning")" "gpt-6.1-terra" "Legacy reasoning effort object is not used as the codex-reasoning model"
clear_model_cache
assert_eq "$(resolve_octopus_model "codex" "codex" "security")" "gpt-6.1-terra" "Legacy reasoning effort object does not break the security phase route"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": { "default": "gpt-6.2-sol", "reasoning": { "default": "medium" }, "reasoning_model": "gpt-5.6-luna" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex-reasoning")" "gpt-5.6-luna" "reasoning_model alias still applies past a legacy effort object"

# Test 5: Phase routing
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": { "default": "gpt-6.1-terra" }
  },
  "routing": {
    "phases": { "deliver": "gpt-5.5" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex" "deliver")" "gpt-5.5" "Phase routing"

# Test 5b: Literal object role routing preserves exact provider model IDs
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "commandcode": { "default": "deepseek/deepseek-v4-pro" }
  },
  "routing": {
    "roles": {
      "researcher": {
        "provider": "commandcode",
        "model": "minimaxai/minimax-m3"
      }
    }
  }
}
EOF
assert_eq "$(resolve_octopus_model "commandcode" "commandcode-research" "probe" "researcher")" "minimaxai/minimax-m3" "Literal object role routing"

# Test 5b.1: Explicit role routing outranks a provider-local role default.
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "commandcode": {
      "default": "deepseek/deepseek-v4-pro",
      "roles": { "researcher": "deepseek/deepseek-v4-flash" }
    }
  },
  "routing": {
    "roles": {
      "researcher": {
        "provider": "commandcode",
        "model": "minimaxai/minimax-m3"
      }
    }
  }
}
EOF
assert_eq "$(resolve_octopus_model "commandcode" "commandcode-research" "probe" "researcher")" "minimaxai/minimax-m3" "Explicit role route beats provider-local role default"

# Test 5c: Literal object phase routing preserves exact provider model IDs
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "commandcode": { "default": "deepseek/deepseek-v4-pro" }
  },
  "routing": {
    "phases": {
      "research": {
        "provider": "commandcode",
        "model": "minimaxai/minimax-m3"
      }
    }
  }
}
EOF
assert_eq "$(resolve_octopus_model "commandcode" "commandcode-research" "research" "")" "minimaxai/minimax-m3" "Literal object phase routing"

# Test 5d: Cross-provider literal role route does not leak its model
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "commandcode": { "default": "deepseek/deepseek-v4-pro" }
  },
  "routing": {
    "roles": {
      "researcher": {
        "provider": "claude",
        "model": "claude-sonnet-4.6"
      }
    },
    "phases": {
      "research": {
        "provider": "commandcode",
        "model": "minimaxai/minimax-m3"
      }
    }
  }
}
EOF
assert_eq "$(resolve_octopus_model "commandcode" "commandcode-research" "research" "researcher")" "minimaxai/minimax-m3" "Cross-provider literal role falls through to matching phase"

# Regression: object-route provider aliases are canonicalized before comparison.
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "agy": { "default": "agy-default" } },
  "routing": {
    "phases": {
      "research": { "provider": "antigravity", "model": "agy-alias-phase" }
    }
  }
}
EOF
assert_eq "$(resolve_octopus_model "agy" "agy" "research" "")" "agy-alias-phase" "Literal object phase routing canonicalizes provider aliases"

# Regression: a cross-provider legacy role route must not mask a matching
# literal object phase route for the provider being resolved.
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "commandcode": { "default": "deepseek/deepseek-v4-pro" } },
  "routing": {
    "roles": { "researcher": "claude:sonnet" },
    "phases": {
      "research": { "provider": "commandcode", "model": "minimaxai/minimax-m3" }
    }
  }
}
EOF
assert_eq "$(resolve_octopus_model "commandcode" "commandcode-research" "research" "researcher")" "minimaxai/minimax-m3" "Cross-provider legacy role falls through to matching object phase"

# Regression: a bare provider alias keeps role-provider precedence over a
# legacy phase model route, while model-like gpt-* values remain model routes.
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "agy": { "default": "agy-default" } },
  "routing": {
    "roles": { "researcher": "gemini" },
    "phases": { "research": "agy-phase-model" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "agy" "agy-research" "research" "researcher")" "agy-default" "Bare gemini alias preserves matching role-provider precedence"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "codex": { "default": "gpt-default" } },
  "routing": {
    "roles": { "logic-reviewer": "gpt-5.5" },
    "phases": { "review": "gpt-phase-model" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex" "review" "logic-reviewer")" "gpt-5.5" "Bare gpt model keeps role precedence over a phase route"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "commandcode": { "default": "deepseek/deepseek-v4-pro" } },
  "routing": {
    "roles": { "logic-reviewer": "deepseek/deepseek-v4-pro" },
    "phases": { "review": "minimaxai/minimax-m3" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "commandcode" "commandcode" "review" "logic-reviewer")" "deepseek/deepseek-v4-pro" "Command Code gateway keeps a vendor-qualified bare role over its phase route"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "openrouter": { "default": "openai/gpt-5.5" } },
  "routing": {
    "roles": { "logic-reviewer": "anthropic/claude-sonnet-4" },
    "phases": { "review": "openai/gpt-5.5" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "openrouter" "openrouter" "review" "logic-reviewer")" "anthropic/claude-sonnet-4" "OpenRouter gateway keeps a cross-vendor bare role over its phase route"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "routing": {
    "roles": { "logic-reviewer": "anthropic/claude-opus-4.8" },
    "phases": { "review": { "provider": "claude", "model": "claude-sonnet-5-6" } }
  }
}
EOF
assert_eq "$(resolve_octopus_model "claude" "claude" "review" "logic-reviewer")" "claude-sonnet-5-6" "Legacy OrcaRouter role does not override a native Claude phase"
assert_eq "$(resolve_octopus_model "orcarouter" "orcarouter" "review" "logic-reviewer")" "anthropic/claude-opus-4.8" "Legacy OrcaRouter role remains selectable through its gateway"

test_case "Native Claude ignores pre-upgrade cached OrcaRouter role selections"
if (
    resolve_octopus_model claude claude review logic-reviewer >/dev/null || exit 1
    current_var="$(compgen -v | grep '^_OCTO_MODEL_CACHE_MC_V[0-9]*_.*_claude_A_claude_P_review_R_logic_reviewer_' | head -1)"
    [[ -n "$current_var" ]] || exit 1
    legacy_key="MC_V5_${current_var#_OCTO_MODEL_CACHE_MC_V*_}"
    cache_file="$(octo_model_cache_file)" || exit 1
    unset "$current_var"
    printf -v "_OCTO_MODEL_CACHE_${legacy_key}" '%s' 'anthropic/claude-opus-4.8'
    memory_result="$(resolve_octopus_model claude claude review logic-reviewer)"
    unset "_OCTO_MODEL_CACHE_${legacy_key}"
    jq -n --arg legacy "$legacy_key" '{($legacy): "anthropic/claude-opus-4.8"}' > "$cache_file" || exit 1
    persistent_result="$(resolve_octopus_model claude claude review logic-reviewer)"
    [[ "$memory_result" == claude-sonnet-5-6 && "$persistent_result" == claude-sonnet-5-6 ]]
); then
    test_pass
else
    test_fail "a pre-upgrade memory or persistent cache entry overrode the native Claude phase"
fi

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "qwen": { "default": "qwen3-coder" } },
  "routing": {
    "roles": { "logic-reviewer": "qwen3-coder" },
    "phases": { "review": "qwen3-max" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "qwen" "qwen" "review" "logic-reviewer")" "qwen3-coder" "Qwen keeps its native bare role over a phase route"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "perplexity": { "default": "sonar-pro" } },
  "routing": {
    "roles": { "researcher": "sonar-pro" },
    "phases": { "research": "sonar" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "perplexity" "perplexity" "research" "researcher")" "sonar-pro" "Perplexity keeps its native bare role over a phase route"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "perplexity": { "default": "sonar-pro" } },
  "routing": {
    "roles": { "researcher": "gpt-5.5" },
    "phases": { "research": "sonar-pro" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "perplexity" "perplexity" "research" "researcher")" "sonar-pro" "Perplexity rejects a known cross-vendor bare role in favor of its phase route"

for default_provider in grok vibe; do
    clear_model_cache
    cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": { "$default_provider": { "default": "default" } },
  "routing": {
    "roles": { "logic-reviewer": "default" },
    "phases": { "review": "${default_provider}-phase" }
  }
}
EOF
    assert_eq "$(resolve_octopus_model "$default_provider" "$default_provider" "review" "logic-reviewer")" "default" "$default_provider keeps its provider-local default role sentinel over a phase route"
done

test_case "catalogued native models resolve to their registry organization"
catalog_family_mismatches=""
while IFS= read -r catalog_model; do
    [[ -n "$catalog_model" ]] || continue
    catalog_provider="$(get_model_capability "$catalog_model" provider)"
    octo_provider_has_capability "$catalog_provider" model-gateway && continue
    catalog_org="$(octo_provider_org "$catalog_provider")"
    route_family="$(_octo_route_value_model_family "$catalog_model")"
    if [[ "$route_family" != "$catalog_org" ]]; then
        catalog_family_mismatches="${catalog_family_mismatches}${catalog_model}:${route_family}->${catalog_org} "
    fi
done < <(octo_model_ids)
if [[ -z "$catalog_family_mismatches" ]]; then
    test_pass
else
    test_fail "model catalog family drift: $catalog_family_mismatches"
fi

# Registry wildcard aliases are data, not shell globs. A matching filesystem
# entry must not replace the literal gpt* alias before its base is compared.
alias_glob_dir="$TEST_TMP_DIR/provider-alias-glob"
mkdir -p "$alias_glob_dir"
: > "$alias_glob_dir/gpt-collision"
previous_pwd="$PWD"
cd "$alias_glob_dir"
alias_glob_result="$(_octo_canonical_known_provider_name "gpt")"
cd "$previous_pwd"
assert_eq "$alias_glob_result" "codex" "Provider wildcard aliases ignore matching filesystem entries"

# Test 6: Recursive reference (codex:spark)
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": { "default": "gpt-6.1-terra", "spark": "gpt-5.6-luna" }
  },
  "routing": {
    "phases": { "deliver": "codex:spark" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex" "deliver")" "gpt-5.6-luna" "Recursive reference"

# Recursive provider references must use the canonical provider for the lookup,
# not only for the cross-provider comparison.
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": { "default": "gpt-6.1-terra", "spark": "gpt-5.6-luna" }
  },
  "routing": {
    "phases": { "deliver": "openai:spark" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex" "deliver")" "gpt-5.6-luna" "Recursive provider alias uses canonical model namespace"

# Test 7: Tier mapping
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": { "default": "gpt-6.1-terra", "mini": "gpt-5.4-mini" }
  },
  "tiers": {
    "budget": { "codex": "mini" }
  }
}
EOF
export OCTOPUS_COST_MODE="budget"
assert_eq "$(resolve_octopus_model "codex" "codex")" "gpt-5.4-mini" "Tier mapping (budget)"
unset OCTOPUS_COST_MODE

# Test 8: Provider-scoped role routing wins over phase routing
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": { "default": "gpt-6.1-terra", "logic_review": "gpt-5.5" },
    "claude": { "default": "claude-sonnet-4.6", "review": "claude-sonnet-5" },
    "agy": { "default": "default" }
  },
  "routing": {
    "phases": { "review": "claude:review" },
    "roles": { "logic-reviewer": "codex:logic_review" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex" "review" "logic-reviewer")" "gpt-5.5" "Provider-scoped role routing overrides review phase routing for matching provider"
clear_model_cache
assert_eq "$(resolve_octopus_model "claude" "claude-sonnet" "review" "logic-reviewer")" "claude-sonnet-5" "Cross-provider role routing falls back to matching phase routing for claude"
clear_model_cache
assert_eq "$(resolve_octopus_model "gemini" "gemini" "review" "logic-reviewer")" "default" "Legacy Gemini routing resolves through Antigravity without cross-provider model leakage"
clear_model_cache
assert_eq "$(resolve_octopus_model "codex" "codex" "review" "arch-reviewer")" "gpt-6.1-terra" "Cross-provider phase routing does not leak claude model to codex"

clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": { "default": "gpt-6.1-terra" },
    "claude": { "default": "claude-sonnet-4.6", "review": "claude-sonnet-5" }
  },
  "routing": {
    "phases": { "review": "claude:review" },
    "roles": { "logic-reviewer": "gpt-5.5" }
  }
}
EOF
assert_eq "$(resolve_octopus_model "claude" "claude-sonnet" "review" "logic-reviewer")" "claude-sonnet-5" "Bare role model invalid for provider falls back to matching phase routing"

# Test 9: Session override
clear_model_cache
cat > "$CONFIG_FILE" << EOF
{
  "version": "3.0",
  "providers": {
    "codex": { "default": "gpt-6.1-terra" }
  },
  "overrides": { "codex": "gpt-5.5" }
}
EOF
assert_eq "$(resolve_octopus_model "codex" "codex")" "gpt-5.5" "Session override"

test_case "an upgrade ignores a cached no-config GPT-5.6 Sol default"
# Legacy IDs stay valid for saved pins, so the Codex cache revision must change.
if (
    export HOME="$CLAUDE_OCTOPUS_WORKSPACE/codex-upgrade-home"
    export TMPDIR="$HOME/tmp"
    mkdir -p "$TMPDIR"
    export CLAUDE_CODE_SESSION="codex-upgrade"
    export OCTOPUS_PROVIDERS_CONFIG="$HOME/absent-providers.json"
    export OCTOPUS_COST_MODE=standard OCTOPUS_ROUTING_POLICY=off OCTOPUS_TASK_CLASS=none
    export OCTOPUS_MODEL_READ_ONLY=false
    unset OCTOPUS_CODEX_MODEL
    clear_model_cache
    resolve_octopus_model codex codex > "$HOME/seed.out"  # in-process, so the cache var stays
    [[ "$(cat "$HOME/seed.out")" == gpt-6.2-sol ]] || exit 1
    current_var="$(compgen -v | grep '^_OCTO_MODEL_CACHE_MC_V[0-9]*_codex_A_codex_' | head -1)"
    [[ -n "$current_var" ]] || exit 1
    # The same key under the revision earlier releases wrote.
    legacy_key="MC_V2_${current_var#_OCTO_MODEL_CACHE_MC_V*_}"
    cache_file=$(octo_model_cache_file) || exit 1
    clear_model_cache
    rm -f "$cache_file"
    printf -v "_OCTO_MODEL_CACHE_${legacy_key}" '%s' gpt-5.6-sol
    [[ "$(resolve_octopus_model codex codex)" == gpt-6.2-sol ]] || exit 1
    clear_model_cache
    jq -n --arg legacy "$legacy_key" '{($legacy): "gpt-5.6-sol"}' > "$cache_file" || exit 1
    [[ "$(resolve_octopus_model codex codex)" == gpt-6.2-sol ]]
); then
    test_pass
else
    test_fail "a pre-upgrade cache entry kept the retiring GPT-5.6 Sol default"
fi

# Cleanup
export HOME="$HOME_ORIG"
rm -rf "$CLAUDE_OCTOPUS_WORKSPACE"
test_summary
;;

frontier-model-policy)
# Contract tests for expensive, explicit-only frontier models.
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Frontier model policy"

export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
mkdir -p "$WORKSPACE_DIR"

source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"
source "$PROJECT_ROOT/scripts/lib/models.sh"
source "$PROJECT_ROOT/scripts/lib/cost.sh"
source "$PROJECT_ROOT/scripts/lib/provider-versions.sh"

test_case "Fable 5.1 and Astra are canonical catalog entries"
if is_known_model claude-fable-5-1 && is_known_model gpt-6-astra &&
   grep -Fxq claude-fable-5-1 < <(octo_model_ids) &&
   grep -Fxq gpt-6-astra < <(octo_model_ids); then
    test_pass
else
    test_fail "missing claude-fable-5-1 or gpt-6-astra from canonical catalog"
fi

test_case "frontier metadata matches provider capabilities and rollout state"
fable_catalog="$(get_model_catalog claude-fable-5-1)"
astra_catalog="$(get_model_catalog gpt-6-astra)"
if [[ "$fable_catalog" == "1000|yes|yes|yes|claude|premium|active" &&
      "$astra_catalog" == "1050|yes|yes|yes|codex|premium|limited" ]]; then
    test_pass
else
    test_fail "unexpected frontier metadata: fable=$fable_catalog astra=$astra_catalog"
fi

test_case "frontier policy makes both models explicit-only and non-automatic"
if [[ "$(get_model_policy claude-fable-5-1)" == "explicit|no|0|1|general" &&
      "$(get_model_policy gpt-6-astra)" == "explicit|no|0|1|limited" ]] &&
   ! octo_model_auto_eligible claude-fable-5-1 &&
   ! octo_model_auto_eligible gpt-6-astra; then
    test_pass
else
    test_fail "expensive frontier models became eligible for automatic routing"
fi

test_case "Astra identity is canonical across transport namespaces"
canonical_forms=(
    "gpt-6-astra"
    "codex:gpt-6-astra"
    "openai/gpt-6-astra"
    "openrouter:openai/gpt-6-astra"
)
canonical_ok=true
for form in "${canonical_forms[@]}"; do
    if [[ "$(octo_model_canonical_id "$form")" != "gpt-6-astra" ]] ||
       [[ "$(get_model_policy "$form")" != "explicit|no|0|1|limited" ]] ||
       octo_model_automatic_target_allowed "$form" openrouter; then
        canonical_ok=false
    fi
done
if [[ "$canonical_ok" == "true" ]]; then
    test_pass
else
    test_fail "an Astra namespace bypassed canonical policy"
fi

test_case "Fable 5.1 docs separate host and SDK-seat prerequisites"
if grep -Fq 'Claude Code v2.1.255 or newer' "$PROJECT_ROOT/README.md" &&
   grep -Fq 'Claude Code v2.1.255 or newer' "$PROJECT_ROOT/CLAUDE.md" &&
   grep -Fq 'CLAUDE_SDK_API_KEY' "$PROJECT_ROOT/README.md" &&
   grep -Fq 'claude-agent' "$PROJECT_ROOT/README.md"; then
    test_pass
else
    test_fail "Fable 5.1 runtime prerequisites are incomplete"
fi

test_case "Fable README distinguishes ordinary pins from exact security seats"
if grep -Fq 'Exact model-qualified Fable security seats fail closed' "$PROJECT_ROOT/README.md"; then
    test_pass
else
    test_fail "Fable README omits the exact-seat security exception"
fi

test_case "model-config exposes explicit-only policy beside frontier models"
model_config_output="$(HOME="$TEST_TMP_DIR/home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" models 2>/dev/null)"
if grep -E '^  gpt-6-astra[[:space:]].*premium[[:space:]]+explicit[[:space:]]+limited$' <<< "$model_config_output" >/dev/null &&
   grep -E '^  claude-fable-5-1[[:space:]].*premium[[:space:]]+explicit[[:space:]]+active$' <<< "$model_config_output" >/dev/null; then
    test_pass
else
    test_fail "model-config hides the explicit-only frontier policy"
fi

test_case "model-config refuses frontier models on literal automatic configuration surfaces"
config_home="$TEST_TMP_DIR/config-home"
mkdir -p "$config_home"
if HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set codex gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" tier standard codex gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" tier budget codex codex:gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set codex.frontier gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" route review codex:gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" route-role reviewer codex:gpt-6-astra >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set claude claude-fable-5-1 >/dev/null 2>&1 ||
   HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set codex gpt-6-astra --session >/dev/null 2>&1; then
    test_fail "explicit-only model was accepted by an automatic config surface"
else
    session_model="$(jq -r '.overrides.codex // empty' "$config_home/.claude-octopus/config/providers.json")"
    if [[ -z "$session_model" ]]; then
        test_pass
    else
        test_fail "rejected Astra override was still persisted"
    fi
fi

test_case "lower-level provider setter refuses stored frontier models"
provider_home="$TEST_TMP_DIR/provider-home"
if HOME="$provider_home" PROJECT_ROOT="$PROJECT_ROOT" bash -c '
    validate_model_name() { [[ -n "${1:-}" ]]; }
    source "$PROJECT_ROOT/scripts/lib/provider-routing.sh" >/dev/null 2>&1
    ! set_provider_model codex gpt-6-astra >/dev/null 2>&1 &&
        ! set_provider_model openrouter openai/gpt-6-astra >/dev/null 2>&1 &&
        ! set_provider_model claude claude-fable-5-1 --session >/dev/null 2>&1
'; then
    test_pass
else
    test_fail "set_provider_model allowed an explicit-only model into providers.json"
fi

test_case "Fable 5.2 remains explicit-only without changing the escalation target"
if is_known_model claude-fable-5-2 &&
   [[ "$(get_model_policy anthropic/claude-fable-5-2)" == "explicit|no|0|0|general" ]] &&
   ! octo_model_automatic_target_allowed claude:claude-fable-5-2 claude &&
   ! HOME="$config_home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set claude claude-fable-5-2 >/dev/null 2>&1 &&
   [[ "$(bash -c 'source "$1/scripts/lib/fable5.sh"; printf "%s" "$FABLE5_MODEL_ID"' _ "$PROJECT_ROOT")" == claude-fable-5-1 ]]; then
    test_pass
else
    test_fail "Fable 5.2 became an automatic target or replaced the saved escalation identity"
fi

test_case "Fable 5.2 client support starts at Claude Code 2.1.321"
if ! octo_claude_model_version_ok 2.1.320 claude-fable-5-2 &&
   ! octo_claude_model_version_ok unknown claude-fable-5-2 &&
   octo_claude_model_version_ok 2.1.321 claude:claude-fable-5-2 &&
   octo_claude_model_version_ok 2.1.322 claude-fable-5-2 &&
   octo_claude_model_version_ok 2.1.255 claude-fable-5-1; then
    test_pass
else
    test_fail "Fable 5.2 CLI floor is missing or changed Fable 5.1 support"
fi

test_case "legacy Fable remains explicit-only"
if [[ "$(get_model_policy claude-fable-5)" == "explicit|no|0|0|general" ]] &&
   ! octo_model_auto_eligible claude-fable-5; then
    test_pass
else
    test_fail "legacy Fable policy drifted"
fi

test_case "unknown models fail closed for automatic routing"
if [[ "$(get_model_policy invented-frontier-model)" == "explicit|no|0|0|unknown" ]] &&
   ! octo_model_auto_eligible invented-frontier-model &&
   ! octo_model_automatic_target_allowed invented-frontier-model codex &&
   octo_model_automatic_target_allowed vendor/custom-model commandcode; then
    test_pass
else
    test_fail "unknown model admission ignored provider custom-model policy"
fi

test_case "current direct API prices are represented exactly"
if [[ "$(get_model_pricing claude-fable-5-1 claude)" == "10.00:50.00" &&
      "$(get_model_pricing gpt-6-astra codex)" == "10.00:50.00" &&
      "$(get_model_pricing openai/gpt-6-astra openrouter)" == "10.00:50.00" &&
      "$(get_model_pricing gpt-5.6-sol codex)" == "5.00:30.00" &&
      "$(get_model_pricing gpt-5.6-terra codex)" == "2.00:12.00" &&
      "$(get_model_pricing gpt-5.6-luna codex)" == "0.20:1.20" &&
      "$(get_model_pricing claude-sonnet-5 claude)" == "2.00:10.00" ]]; then
    test_pass
else
    test_fail "frontier or adjacent model pricing is stale"
fi

test_case "namespaced Astra pricing applies the long-context rule"
if [[ "$(octo_effective_model_pricing openai/gpt-6-astra 300000 10 50)" == "20.000000:75.000000" ]]; then
    test_pass
else
    test_fail "namespaced Astra missed its request-size tariff"
fi

test_case "Astra cost estimates include the long-context multiplier"
is_api_based_provider() { return 0; }
estimate_tokens() { printf '%s\n' 300000; }
astra_long_cost="$(estimate_agent_call_cost codex-api gpt-6-astra ignored)"
estimate_tokens() { printf '%s\n' 272000; }
astra_threshold_cost="$(estimate_agent_call_cost codex-api gpt-6-astra ignored)"
if [[ "$astra_long_cost" == "51.000000" && "$astra_threshold_cost" == "29.920000" ]]; then
    test_pass
else
    test_fail "Astra multiplier mismatch: long=$astra_long_cost threshold=$astra_threshold_cost"
fi

test_case "native usage parsing preserves separate input and output counts"
SUPPORTS_NATIVE_TASK_METRICS=true
SUPPORTS_OTEL_SPEED=false
parse_task_metrics $'<usage>\ninput_tokens: 272001\noutput_tokens: 127999\ntotal_tokens: 400000\ntool_uses: 3\nduration_ms: 1000\n</usage>'
if [[ "${_PARSED_INPUT_TOKENS:-}" == "272001" &&
      "${_PARSED_OUTPUT_TOKENS:-}" == "127999" &&
      "$_PARSED_TOKENS" == "400000" ]]; then
    test_pass
else
    test_fail "native usage parser discarded input/output token counts"
fi

test_case "session usage prices Astra from native input and output counts"
DRY_RUN=false
log() { :; }
init_usage_tracking
: > "${USAGE_FILE}.log"
record_agent_complete "astra-native-split" codex-api gpt-6-astra "" frontier \
    400000 0 1 272001 127999
native_usage="$(generate_usage_json | jq -r '.calls[-1] | [.input_tokens, .output_tokens, .total_tokens, .cost_usd] | join(":")')"
if [[ "$native_usage" == "272001:127999:400000:15.039945" ]]; then
    test_pass
else
    test_fail "session usage lost native token counts or Astra pricing: $native_usage"
fi

test_case "dry-run usage tracking leaves no start artifact"
DRY_RUN=true
dry_metrics_id="$(record_agent_start codex-api gpt-6-astra ignored frontier)"
if [[ -n "$dry_metrics_id" && ! -e "$WORKSPACE_DIR/.agent-start-$dry_metrics_id" ]]; then
    test_pass
else
    test_fail "dry-run usage tracking created a start artifact"
fi
DRY_RUN=false

test_case "session usage uses the measured prompt when only native total is available"
estimate_tokens() { printf '%s\n' 272001; }
prompt_metrics_id="$(record_agent_start codex-api gpt-6-astra ignored frontier)"
record_agent_complete "$prompt_metrics_id" codex-api gpt-6-astra "" frontier 400000 0 1
fallback_usage="$(generate_usage_json | jq -r '.calls[-1] | [.input_tokens, .output_tokens, .total_tokens, .cost_usd] | join(":")')"
if [[ "$fallback_usage" == "272001:127999:400000:15.039945" ]]; then
    test_pass
else
    test_fail "session usage ignored measured prompt tokens: $fallback_usage"
fi

test_case "legacy metrics tracking uses canonical Astra input and output pricing"
source "$PROJECT_ROOT/scripts/metrics-tracker.sh"
if [[ "$(get_model_cost openai/gpt-6-astra)" == "10.00" &&
      "$(get_model_cost codex:gpt-6-astra)" == "10.00" ]]; then
    test_pass
else
    test_fail "legacy metrics pricing did not canonicalize namespaced Astra IDs"
fi

test_case "legacy metrics tracking prices GPT-6.x Astra, Fable 5.2 and Opus 4.5 without the fallback"
if [[ "$(get_model_cost gpt-6.3-astra)" == "8.00" &&
      "$(get_model_cost codex:gpt-6.2-astra)" == "8.00" &&
      "$(get_model_cost claude-fable-5-2)" == "8.00" &&
      "$(get_model_cost claude-opus-4-5)" == "5.00" &&
      "$(get_model_cost claude-opus-4.5)" == "5.00" &&
      "$(get_model_cost claude-opus-4-5-20251101)" == "5.00" ]]; then
    test_pass
else
    test_fail "legacy metrics pricing fell back to the default or used a stale rate"
fi

test_case "legacy metrics tracking uses native Astra input and output counts"
METRICS_BASE="$TEST_TMP_DIR/metrics"
mkdir -p "$METRICS_BASE"
init_metrics_tracking
metrics_id="astra-test"
printf '%s|%s\n' "$(date +%s)" 300000 > "$METRICS_BASE/.agent-start-$metrics_id"
record_agent_complete "$metrics_id" codex gpt-6-astra "" frontier 400000 0 1 272001 127999
metrics_cost="$(jq -r '.phases[0].estimated_cost_usd' "$METRICS_BASE/metrics-session.json")"
if [[ "$metrics_cost" == "15.0399" ]]; then
    test_pass
else
    test_fail "legacy metrics tracker discarded native input/output counts: $metrics_cost"
fi

test_case "legacy metrics token totals include estimated prompt and output"
metrics_id="estimated-token-test"
printf '%s|%s\n' "$(date +%s)" 300 > "$METRICS_BASE/.agent-start-$metrics_id"
record_agent_complete "$metrics_id" codex gpt-5.6-sol "$(printf '%400s' '')" frontier
estimated_tokens="$(jq -r '.phases[1].estimated_tokens' "$METRICS_BASE/metrics-session.json")"
if [[ "$estimated_tokens" == "400" ]]; then
    test_pass
else
    test_fail "legacy metrics tracker recorded $estimated_tokens estimated tokens instead of 400"
fi

test_case "Astra requires the Codex release that added its catalog entry"
if ! octo_codex_model_version_ok 0.153.0 gpt-6-astra &&
   ! octo_codex_model_version_ok 0.153.0 openai/gpt-6-astra &&
   octo_codex_model_version_ok 0.153.1 gpt-6-astra &&
   octo_codex_model_version_ok 0.153.3 gpt-6-astra &&
   ! octo_codex_model_version_ok unknown gpt-6-astra &&
   octo_codex_model_version_ok 0.144.0 gpt-5.6-sol; then
    test_pass
else
    test_fail "Astra's model-specific Codex version gate is missing"
fi

test_case "Codex command construction refuses Astra on an old CLI"
PLUGIN_DIR="$PROJECT_ROOT"
log() { :; }
source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
fake_codex_bin="$TEST_TMP_DIR/fake-codex-bin"
mkdir -p "$fake_codex_bin"
cat > "$fake_codex_bin/codex" <<'EOF'
#!/bin/sh
printf 'codex-cli %s\n' "${OCTOPUS_TEST_CODEX_VERSION:?}"
EOF
chmod +x "$fake_codex_bin/codex"
if PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.153.0 \
   _build_codex_exec_command gpt-6-astra '--sandbox workspace-write' '' >/dev/null 2>&1; then
    test_fail "old Codex CLI was allowed to dispatch Astra"
else
    astra_command="$(PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.153.1 \
        _build_codex_exec_command gpt-6-astra '--sandbox workspace-write' '' 2>/dev/null || true)"
    if [[ "$astra_command" == 'codex exec --skip-git-repo-check --model gpt-6-astra --sandbox workspace-write -' ]]; then
        test_pass
    else
        test_fail "supported Codex CLI could not dispatch an explicit Astra pin"
    fi
fi

test_case "Astra version lookup ignores the removed environment override"
reported_version="$(PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.153.0 \
    OCTO_CODEX_VERSION_OVERRIDE=9.9.9 octo_codex_installed_version)"
if [[ "$reported_version" == "0.153.0" ]]; then
    test_pass
else
    test_fail "version lookup trusted OCTO_CODEX_VERSION_OVERRIDE: $reported_version"
fi

for model in gpt-6.2-sol gpt-6.2-astra; do
    # Sol is the Codex default; Astra stays an explicit pin. Both need 0.171.0.
    test_case "$model keeps its routing policy and needs Codex 0.171.0 or later"
    if [[ "$model" == gpt-6.2-sol ]]; then
        auto_ok() { octo_model_auto_eligible "$1" && octo_model_automatic_target_allowed "codex:$1" codex; }
    else
        auto_ok() { ! octo_model_auto_eligible "$1" && ! octo_model_automatic_target_allowed "codex:$1" codex; }
    fi
    if auto_ok "$model" &&
       ! octo_codex_model_version_ok unknown "$model" &&
       ! PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.170.0 \
            _build_codex_exec_command "$model" '--sandbox read-only' '' >/dev/null 2>&1 &&
       command_line="$(PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.171.0 \
            _build_codex_exec_command "$model" '--sandbox read-only' '')" &&
       [[ "$command_line" == "codex exec --skip-git-repo-check --model $model --sandbox read-only -" ]]; then
        test_pass
    else
        test_fail "$model violated its routing policy or minimum-version contract"
    fi
done

test_case "gpt-6.3-astra is explicit-only and needs Codex 0.177.3 or later"
if [[ "$(get_model_policy gpt-6.3-astra)" == "explicit|no|0|0|general" ]] &&
   [[ "$(octo_codex_model_min_version gpt-6.3-astra)" == 0.177.3 ]] &&
   ! octo_model_auto_eligible gpt-6.3-astra &&
   ! octo_model_automatic_target_allowed codex:gpt-6.3-astra codex &&
   ! octo_codex_model_version_ok unknown gpt-6.3-astra &&
   ! octo_codex_model_version_ok 0.177.2 gpt-6.3-astra &&
   octo_codex_model_version_ok 0.177.3 codex:gpt-6.3-astra &&
   ! PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.177.2 \
        _build_codex_exec_command gpt-6.3-astra '--sandbox read-only' '' >/dev/null 2>&1 &&
   command_line="$(PATH="$fake_codex_bin:$PATH" OCTOPUS_TEST_CODEX_VERSION=0.177.3 \
        _build_codex_exec_command gpt-6.3-astra '--sandbox read-only' '')" &&
   [[ "$command_line" == "codex exec --skip-git-repo-check --model gpt-6.3-astra --sandbox read-only -" ]]; then
    test_pass
else
    test_fail "gpt-6.3-astra violated its explicit-only policy or 0.177.3 floor"
fi

test_summary
;;

model-config-role-routing)
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "model-config role routing"

HELPER="$SCRIPT_DIR/../../scripts/helpers/octo-model-config.sh"
TMP_HOME="$(mktemp -d)"
TMP_OUT="$TMP_HOME/model-config-role-route.out"
TMP_ERR="$TMP_HOME/model-config-bad-role.out"
trap 'rm -rf "$TMP_HOME"' EXIT

run_helper() {
    HOME="$TMP_HOME" "$HELPER" "$@"
}

test_case "route-role writes routing.roles override"
run_helper route-role qa-reviewer codex:council >"$TMP_OUT"
if jq -e '.routing.roles["qa-reviewer"] == "codex:council"' "$TMP_HOME/.claude-octopus/config/providers.json" >/dev/null; then
    test_pass
else
    test_fail "route-role did not write expected role override"
fi

test_case "show roles displays explicit overrides"
run_helper route-role researcher agy:default >"$TMP_OUT"
if run_helper show roles | grep -c 'researcher.*agy:default' >/dev/null; then
    test_pass
else
    test_fail "show roles did not display role override"
fi

test_case "unroute-role removes override"
run_helper unroute-role qa-reviewer >"$TMP_OUT"
if jq -e '.routing.roles["qa-reviewer"] == null' "$TMP_HOME/.claude-octopus/config/providers.json" >/dev/null; then
    test_pass
else
    test_fail "unroute-role did not remove role override"
fi

test_case "invalid role name is rejected"
if run_helper route-role 'bad role' codex:default >"$TMP_ERR" 2>&1; then
    test_fail "invalid role name unexpectedly succeeded"
elif grep -c 'Invalid role' "$TMP_ERR" >/dev/null; then
    test_pass
else
    test_fail "invalid role error message missing"
fi

test_case "TrustedRouter rejects a comma-delimited model before changing the saved override"
trustedrouter_config="$TMP_HOME/.claude-octopus/config/providers.json"
if run_helper set trustedrouter deepseek/deepseek-v4-flash --session >"$TMP_OUT" &&
   cp "$trustedrouter_config" "$TEST_TMP_DIR/trustedrouter-config-before.json" &&
   ! run_helper set trustedrouter vendor/one,vendor/two --session >"$TMP_ERR" 2>&1 &&
   ! run_helper set trustedrouter vendor/one,vendor/two >"$TMP_ERR" 2>&1 &&
   cmp -s "$trustedrouter_config" "$TEST_TMP_DIR/trustedrouter-config-before.json"; then
    test_pass
else
    test_fail "invalid TrustedRouter model changed the saved configuration"
fi

test_case "model syntax rejection leaves configuration unchanged across commands"
cp "$TMP_HOME/.claude-octopus/config/providers.json" "$TMP_HOME/config-before.json"
unsafe_models=(
    '/absolute/model' 'bad;model' 'bad|model' 'bad&model' 'bad$model'
    'bad`model`' "bad'model" 'bad"model' 'bad<model' 'bad>model'
    'bad!model' 'bad*model' 'bad?model' 'bad[model' 'bad]model'
    'bad{model' 'bad}model' 'bad\model' 'bad$(model)' $'bad\nmodel' $'bad\tmodel'
    $'bad\rmodel' ' ( )'
)
validation_failed=false
for model in "${unsafe_models[@]}"; do
    for command in set tier route route-role; do
        case "$command" in
            set) args=(set agy "$model") ;;
            tier) args=(tier standard agy "$model") ;;
            route) args=(route research "agy:$model") ;;
            route-role) args=(route-role researcher "agy:$model") ;;
        esac
        if run_helper "${args[@]}" >"$TMP_ERR" 2>&1 ||
           ! grep -q 'Invalid' "$TMP_ERR" ||
           grep -q 'invalid regular expression' "$TMP_ERR" ||
           ! cmp -s "$TMP_HOME/config-before.json" "$TMP_HOME/.claude-octopus/config/providers.json"; then
            test_fail "$command did not reject unsafe model [$model] without changing config"
            validation_failed=true
            break 2
        fi
    done
done
[[ "$validation_failed" == true ]] || test_pass

test_case "standard model IDs remain valid without regex errors"
if run_helper set codex gpt-5.6-sol >"$TMP_OUT" 2>"$TMP_ERR" &&
   run_helper set opencode openai/gpt-5 >"$TMP_OUT" 2>>"$TMP_ERR" &&
   [[ ! -s "$TMP_ERR" ]]; then
    test_pass
else
    test_fail "valid model IDs failed or printed validation errors"
fi

test_case "Antigravity display labels work in all model configuration commands"
label='Gemini 3.1 Pro (High)'
if run_helper set agy "$label" >"$TMP_OUT" 2>"$TMP_ERR" &&
   run_helper tier standard agy "$label" >"$TMP_OUT" 2>>"$TMP_ERR" &&
   run_helper route research "agy:$label" >"$TMP_OUT" 2>>"$TMP_ERR" &&
   run_helper route-role researcher "agy:$label" >"$TMP_OUT" 2>>"$TMP_ERR" &&
   [[ ! -s "$TMP_ERR" ]] &&
   jq -e --arg label "$label" '
       .providers.agy.default == $label and
       .tiers.standard.agy == $label and
       .routing.phases.research == ("agy:" + $label) and
       .routing.roles.researcher == ("agy:" + $label)
   ' "$TMP_HOME/.claude-octopus/config/providers.json" >/dev/null; then
    test_pass
else
    test_fail "Antigravity display labels were rejected, corrupted, or printed regex errors"
fi

test_case "display-name exceptions do not apply to other providers"
cp "$TMP_HOME/.claude-octopus/config/providers.json" "$TMP_HOME/config-before.json"
if run_helper set opencode 'custom model (High)' >"$TMP_ERR" 2>&1 ||
   ! grep -q 'Invalid model name' "$TMP_ERR" ||
   ! cmp -s "$TMP_HOME/config-before.json" "$TMP_HOME/.claude-octopus/config/providers.json"; then
    test_fail "a non-Antigravity model bypassed syntax validation"
else
    test_pass
fi

test_case "retired models including provider-qualified codex:o3 and claude-opus-4.6-fast are rejected across config commands"
cp "$TMP_HOME/.claude-octopus/config/providers.json" "$TMP_HOME/config-before.json"
retired_ok=true
for pair in "codex|o3" "codex|codex:o3" "claude|claude-opus-4.6-fast" "claude|claude:claude-opus-4.6-fast"; do
    r_prov="${pair%%|*}"
    r_target="${pair#*|}"
    r_route="$r_target"
    [[ "$r_route" == *:* ]] || r_route="${r_prov}:${r_target}"
    if run_helper set "$r_prov" "$r_target" >"$TMP_ERR" 2>&1 ||
       run_helper tier standard "$r_prov" "$r_target" >"$TMP_ERR" 2>&1 ||
       run_helper route research "$r_route" >"$TMP_ERR" 2>&1 ||
       ! cmp -s "$TMP_HOME/config-before.json" "$TMP_HOME/.claude-octopus/config/providers.json"; then
        retired_ok=false
        break
    fi
done
if [[ "$retired_ok" == true ]] &&
   run_helper route research codex:default >"$TMP_OUT" 2>"$TMP_ERR" &&
   run_helper route develop codex:reasoning >"$TMP_OUT" 2>>"$TMP_ERR"; then
    test_pass
else
    test_fail "a retired model bypassed config policy or a symbolic route was rejected"
fi

test_summary
;;

tier-reasoning)
set -euo pipefail
ROOT="$(cd -P -- "$SUITE_DIR/../.." && pwd -P)"
source "$ROOT/tests/helpers/test-framework.sh"
test_suite "Cost tier reasoning profiles"
export PLUGIN_DIR="${TIER_LIB_ROOT:-$ROOT}" OCTOPUS_MODEL_READ_ONLY=true
export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json"
export OCTOPUS_SKIP_PROVIDER_PROBES=1
export _BARE_OPT=""
export SUPPORTS_EFFORT_COMMAND=true SUPPORTS_EFFORT_CLI_FLAG=true
unset OCTOPUS_CODEX_MODEL CLAUDE_MODEL OCTOPUS_CLAUDE_MODEL OCTOPUS_REASONING_LEVEL OCTOPUS_CODEX_REASONING OCTOPUS_COST_MODE
log() { :; }
source "$PLUGIN_DIR/scripts/lib/model-resolver.sh"
source "$PLUGIN_DIR/scripts/lib/dispatch.sh"
_octopus_require_codex_model_version() { return 0; }
configure() {
    cat > "$OCTOPUS_PROVIDERS_CONFIG" <<'JSON'
{"cost_mode":"budget","providers":{"codex":{"default":"gpt-6.2-sol","mini":"gpt-5.6-luna","reasoning_effort":"high"},"claude":{"default":"claude-sonnet-5","budget":"claude-haiku-4.5","reasoning_effort":"high"}},"tiers":{"budget":{"codex":{"capability":"mini","reasoning":"low"},"claude":{"capability":"budget","reasoning":"medium"}},"standard":{"codex":"default"}}}
JSON
}
edit_config() {
    jq "$1" "$OCTOPUS_PROVIDERS_CONFIG" > "$TEST_TMP_DIR/edited.json"
    mv "$TEST_TMP_DIR/edited.json" "$OCTOPUS_PROVIDERS_CONFIG"
}
expect() {
    test_case "$1"
    if [[ "$2" == "$3" ]]; then test_pass
    else test_fail "expected [$3], got [$2]"; fi
}
configure
expect "object tier resolves its capability" "$(resolve_octopus_model codex codex)" gpt-5.6-luna
expect "object tier effort overrides provider default" "$(octopus_resolve_reasoning_level codex)" low
expect "Claude tier selects a budget model" "$(resolve_octopus_model claude claude)" claude-haiku-4.5
expect "Claude tier selects its effort" "$(octopus_resolve_reasoning_level claude)" medium
command_line="$(get_agent_command codex develop implementer)" || command_line=dispatch-failed
expect "Codex dispatch carries the tier effort" "$([[ "$command_line" == *'model_reasoning_effort="low"'* && "$command_line" == *'--model gpt-5.6-luna'* ]] && echo yes || echo no)" yes
command_line="$(get_agent_command claude develop implementer)" || command_line=dispatch-failed
expect "Claude dispatch carries the tier effort" "$([[ "$command_line" == *'--effort medium'* && "$command_line" == *'--model claude-haiku-4-5'* ]] && echo yes || echo no)" yes
expect "environment effort wins" "$(OCTOPUS_CODEX_REASONING=medium octopus_resolve_reasoning_level codex)" medium
expect "environment model bypasses tier effort" "$(OCTOPUS_CODEX_MODEL=gpt-6.2-sol octopus_resolve_reasoning_level codex)" high
expect "exact model seat bypasses tier effort" "$(octopus_resolve_reasoning_level codex '' '' codex:gpt-6.2-sol)" high
expect "capability seat bypasses tier effort" "$(octopus_resolve_reasoning_level codex '' '' codex-mini)" high
edit_config '.routing.phases.develop = {provider:"codex",model:"gpt-6.2-sol",reasoning:"medium"}'
expect "phase effort wins" "$(octopus_resolve_reasoning_level codex develop)" medium
edit_config 'del(.routing.phases.develop.reasoning)'
expect "phase model does not inherit tier effort" "$(octopus_resolve_reasoning_level codex develop)" high
edit_config 'del(.routing) | .overrides.codex = "gpt-6.2-sol"'
expect "session model does not inherit tier effort" "$(octopus_resolve_reasoning_level codex)" high
configure
expect "environment cost mode keeps legacy strings" "$(OCTOPUS_COST_MODE=standard resolve_octopus_model codex codex)" gpt-6.2-sol
expect "legacy string effort uses provider default" "$(OCTOPUS_COST_MODE=standard octopus_resolve_reasoning_level codex)" high
edit_config 'del(.tiers.budget.codex.reasoning)'
expect "object without effort uses provider default" "$(octopus_resolve_reasoning_level codex)" high
configure
edit_config '.tiers.budget.codex.reasoning = "arbitrary"'
test_case "invalid effort fails closed"
if octopus_resolve_reasoning_level codex >/dev/null 2>&1; then test_fail "invalid effort admitted"; else test_pass; fi
for invalid_profile in '{capability:"mini",reasoning:7}' '{capability:"mini",reasoning:false}' '{capability:"mini",reasoning:null}' '{capability:"mini",reasoning:[]}' '{capability:"mini",reasoning:{}}' '{capability:""}' '{}'; do
    configure
    edit_config ".tiers.budget.codex = $invalid_profile"
    test_case "effort resolution rejects a malformed selected object tier: $invalid_profile"
    if octopus_resolve_reasoning_level codex >/dev/null 2>&1; then
        test_fail "malformed tier silently used provider effort"
    else
        test_pass
    fi
done
configure
edit_config '.tiers.budget.codex.reasoning = 7'
expect "an explicit model bypasses malformed tier effort" "$(OCTOPUS_CODEX_MODEL=gpt-6.2-sol octopus_resolve_reasoning_level codex)" high
expect "an explicit effort bypasses malformed tier effort" "$(OCTOPUS_CODEX_REASONING=medium octopus_resolve_reasoning_level codex)" medium
expect "a malformed inactive tier does not affect legacy strings" "$(OCTOPUS_COST_MODE=standard octopus_resolve_reasoning_level codex)" high
edit_config '.routing.phases.develop = {provider:"codex",model:"gpt-6.2-sol"}'
expect "an explicit phase model bypasses malformed tier effort" "$(octopus_resolve_reasoning_level codex develop)" high
configure
edit_config '.tiers.budget.codex.capability = "gpt-6-astra"'
expect "object tier preserves explicit-only restrictions" "$(resolve_octopus_model codex codex)" gpt-6.2-sol
expect "rejected tier cannot supply effort" "$(octopus_resolve_reasoning_level codex)" high
configure
resolve_octopus_model codex codex >/dev/null
expect "a model cache entry cannot hide tier effort" "$(octopus_resolve_reasoning_level codex)" low
edit_config '.tiers.budget.codex.reasoning = "auto"'
expect "explicit automatic effort does not inherit provider high" "$(octopus_resolve_reasoning_level codex)" ''
configure
expect "an allowlist fallback does not inherit tier effort" "$(OCTOPUS_CODEX_ALLOWED_MODELS=gpt-6.2-sol octopus_resolve_reasoning_level codex)" high
expect "a dispatched allowlist fallback does not inherit tier effort" "$(OCTOPUS_CODEX_ALLOWED_MODELS=gpt-6.2-sol octopus_resolve_reasoning_level codex '' '' codex gpt-6.2-sol)" high
command_line="$(OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-sonnet-5 get_agent_command claude develop implementer)"
expect "Claude fallback uses provider effort instead of discarded tier effort" "$([[ "$command_line" == *'--model claude-sonnet-5'* && "$command_line" == *'--effort high'* ]] && echo yes || echo no)" yes
# Effort belongs to the final model after admission, including cache or gate replacements.
configure
for claude_seat in claude claude-sonnet; do
    command_line="$(
        get_agent_model() { echo claude-haiku-4.5; }
        _octopus_apply_nonexact_fable_input_gate() { echo claude-sonnet-5; }
        get_agent_command "$claude_seat" develop implementer
    )" || command_line=dispatch-failed
    expect "$claude_seat replacement uses provider effort instead of discarded tier effort" "$([[ "$command_line" == *'--model claude-sonnet-5'* && "$command_line" == *'--effort high'* ]] && echo yes || echo no)" yes
    command_line="$(
        get_agent_model() { echo claude-haiku-4.5; }
        _octopus_apply_nonexact_fable_input_gate() { echo claude-sonnet-5; }
        octopus_resolve_reasoning_level() { [[ "${5:-}" == claude-sonnet-5 ]] || return 1; echo high; }
        get_agent_command "$claude_seat" develop implementer
    )" || command_line=dispatch-failed
    expect "$claude_seat resolves effort after the model gate" "$([[ "$command_line" == *'--effort high'* ]] && echo yes || echo no)" yes
done
for invalid_tier in false true 7 '[]' '["default"]'; do
    configure
    edit_config ".providers.opencode = {default:\"opencode/default\"} | .tiers.budget.opencode = $invalid_tier"
    test_case "selected tier rejects non-string/non-object value: $invalid_tier"
    if resolve_octopus_model opencode opencode >/dev/null 2>&1; then test_fail "invalid tier admitted"; else test_pass; fi
done
for fallback_tier in null missing; do
    configure
    if [[ "$fallback_tier" == missing ]]; then edit_config 'del(.tiers.budget.codex)'
    else edit_config '.tiers.budget.codex = null'; fi
    expect "$fallback_tier tier preserves the provider default" "$(resolve_octopus_model codex codex)" gpt-6.2-sol
done
configure
edit_config '.tiers.budget.codex = {reasoning:"low"}'
test_case "missing capability fails closed"
if resolve_octopus_model codex codex >/dev/null 2>&1; then test_fail "missing capability admitted"; else test_pass; fi
configure
edit_config '.cost_mode = "premium" | .tiers.premium.codex = {capability:"default",reasoning:"low"} | .routing.frontier.codex = {model:"gpt-6-astra",mode:"bounded"}'
export OCTOPUS_MAX_COST_USD=10 OCTOPUS_DISPATCH_PREVIEW=true
octo_codex_installed_version() { echo 0.171.0; }
command_line="$(get_agent_command codex define architect 4000)"
expect "frontier replacement keeps provider effort instead of discarded tier effort" "$([[ "$command_line" == *'--model gpt-6-astra'* && "$command_line" == *'model_reasoning_effort="high"'* ]] && echo yes || echo no)" yes
command_line="$(OCTOPUS_CODEX_REASONING=medium get_agent_command codex define architect 4000)"
expect "frontier replacement still honors explicit effort" "$([[ "$command_line" == *'--model gpt-6-astra'* && "$command_line" == *'model_reasoning_effort="medium"'* ]] && echo yes || echo no)" yes
command_line="$(get_agent_command codex define implementer 4000)"
expect "a non-escalated tier retains its effort" "$([[ "$command_line" == *'--model gpt-6.2-sol'* && "$command_line" == *'model_reasoning_effort="low"'* ]] && echo yes || echo no)" yes
configure
export OPENAI_COMPAT_BASE_URL=https://example.invalid/v1 "OPENAI_API_KEY=test-only"
edit_config '.providers["openai-compatible-agent"] = {default:"shared-model",reasoning_effort:"high"} | .providers["openai-compatible"] = {default:"shared-model"} | .providers["openai-tools"] = {default:"shared-model"} | .tiers.budget["openai-compatible-agent"] = {capability:"default",reasoning:"low"}'
for compatible_seat in openai-compatible openai-tools; do
    command_line="$(get_agent_command "$compatible_seat" develop implementer)"
    expect "$compatible_seat cannot borrow another provider's tier effort" "$([[ "$command_line" == *'--model shared-model'* && "$command_line" == *'--reasoning-effort high'* ]] && echo yes || echo no)" yes
    command_line="$(OCTOPUS_OPENAI_COMPATIBLE_MODEL=shared-model OCTOPUS_OPENAI_TOOLS_MODEL=shared-model get_agent_command "$compatible_seat" develop implementer)"
    expect "$compatible_seat explicit pin cannot borrow same-model tier effort" "$([[ "$command_line" == *'--model shared-model'* && "$command_line" == *'--reasoning-effort high'* ]] && echo yes || echo no)" yes
done
edit_config '.tiers.budget["openai-compatible"] = {capability:"default",reasoning:"medium"} | .tiers.budget["openai-tools"] = {capability:"default",reasoning:"medium"}'
for compatible_seat in openai-compatible openai-tools openai-compatible-agent; do
    compatible_effort=medium
    [[ "$compatible_seat" != openai-compatible-agent ]] || compatible_effort=low
    command_line="$(get_agent_command "$compatible_seat" develop implementer)"
    expect "$compatible_seat uses its own tier effort" "$([[ "$command_line" == *"--reasoning-effort $compatible_effort"* ]] && echo yes || echo no)" yes
    command_line="$(OCTOPUS_OPENAI_COMPATIBLE_AGENT_REASONING=high get_agent_command "$compatible_seat" develop implementer)"
    expect "$compatible_seat preserves the existing explicit effort override" "$([[ "$command_line" == *'--reasoning-effort high'* ]] && echo yes || echo no)" yes
done
configure
edit_config '.tiers.standard.codex = {capability:"default",reasoning:"medium"} | .tiers.budget.codex.reasoning = 7'
expect "an active object tier ignores a malformed inactive tier" "$(OCTOPUS_COST_MODE=standard octopus_resolve_reasoning_level codex)" medium
for inactive_mode in '"invalid"' '[]' false 7 null; do
    configure
    edit_config ".tiers.unused = $inactive_mode"
    expect "inactive mode $inactive_mode cannot suppress active tier effort" "$(octopus_resolve_reasoning_level codex)" low
    command_line="$(get_agent_command codex develop implementer)" || command_line=dispatch-failed
    expect "dispatch preserves active effort beside inactive mode $inactive_mode" "$([[ "$command_line" == *'model_reasoning_effort="low"'* ]] && echo yes || echo no)" yes
done
configure
edit_config '.providers["anthropic-api"] = {default:"claude-sonnet-5-5",reasoning_effort:"high"} | .tiers.budget["anthropic-api"] = {capability:"default",reasoning:"auto"}'
command_line="$(get_agent_command anthropic-api probe researcher)" || command_line=dispatch-failed
expect "API tier automatic effort stays automatic at dispatch" "$([[ "$command_line" == *'--effort auto'* ]] && echo yes || echo no)" yes
command_line="$(OCTOPUS_ANTHROPIC_API_REASONING=medium get_agent_command anthropic-api probe researcher)" || command_line=dispatch-failed
expect "explicit API effort wins over automatic tier effort" "$([[ "$command_line" == *'--effort medium'* ]] && echo yes || echo no)" yes
edit_config 'del(.tiers.budget["anthropic-api"].reasoning)'
command_line="$(get_agent_command anthropic-api probe researcher)" || command_line=dispatch-failed
expect "API tier without effort keeps its configured provider effort" "$([[ "$command_line" == *'--effort high'* ]] && echo yes || echo no)" yes
edit_config 'del(.providers["anthropic-api"].reasoning_effort)'
command_line="$(get_agent_command anthropic-api probe researcher)" || command_line=dispatch-failed
expect "API seat without configured effort retains the high default" "$([[ "$command_line" == *'--effort high'* ]] && echo yes || echo no)" yes
edit_config '.tiers.budget["anthropic-api"] = {capability:"claude-opus-5-5",reasoning:"low"}'
command_line="$(get_agent_model() { echo claude-sonnet-5-5; }; get_agent_command anthropic-api probe researcher)" || command_line=dispatch-failed
expect "API replacement model cannot inherit the discarded tier effort" "$([[ "$command_line" == *'--model claude-sonnet-5-5'* && "$command_line" == *'--effort high'* ]] && echo yes || echo no)" yes
configure
source "$PLUGIN_DIR/scripts/lib/fallback-chain.sh"
edit_config '.cost_mode = "standard" | .providers.codex.default = "codex:o3" | .providers.claude.default = "claude-opus-4.6-fast" | .tiers.standard.codex = "default" | .tiers.standard.claude = "default"'
codex_saved_res="$(resolve_octopus_model codex codex)"
claude_saved_res="$(resolve_octopus_model claude claude)"
test_case "saved retired defaults and automatic fallback specs never resolve to o3 or claude-opus-4.6-fast"
if [[ "$codex_saved_res" == "gpt-6.2-sol" ]] &&
   [[ "$claude_saved_res" != "claude-opus-4.6-fast" && "$claude_saved_res" == claude-* ]] &&
   ! octo_fallback_admit_automatic_spec codex:o3 &&
   ! octo_fallback_admit_automatic_spec claude:claude-opus-4.6-fast; then
    test_pass
else
    test_fail "saved retired defaults leaked: codex=[$codex_saved_res] claude=[$claude_saved_res]"
fi
test_case "every saved Codex Spark shape resolves to Luna and leaves the file alone"
spark_failures=""
while IFS='~' read -r spark_label spark_edit spark_phase spark_role; do
    configure
    edit_config '.providers.codex = {default:"gpt-6.2-sol",mini:"gpt-6.1-terra",spark:"gpt-5.6-luna"} | .routing = {} | .tiers = {} | .cost_mode = "standard" | '"${spark_edit//SPARK/gpt-5.3-codex-spark}"
    [[ "$spark_label" != escaped* ]] || sed -i.bak 's/codex-spark"/codex-\\u0073park"/' "$OCTOPUS_PROVIDERS_CONFIG"
    spark_before="$(cksum < "$OCTOPUS_PROVIDERS_CONFIG")"
    spark_res="$(resolve_octopus_model codex codex "$spark_phase" "$spark_role" 2>/dev/null)" || spark_res=failed
    [[ "$spark_res" == gpt-5.6-luna && "$(cksum < "$OCTOPUS_PROVIDERS_CONFIG")" == "$spark_before" ]] ||
        spark_failures+="$spark_label=[$spark_res] "
done <<'SHAPES'
default~.providers.codex.default = "SPARK"~~
override~.overrides.codex = "SPARK"~~
escaped override~.overrides.codex = "SPARK"~~
qualified override~.overrides.codex = "openai:SPARK"~~
namespaced default~.providers.codex.default = "openai/SPARK"~~
string route to the default~.routing.phases.review = "codex:SPARK" | .providers.codex.default = "gpt-5.6-luna" | .providers.codex["5.6-luna"] = "gpt-5.3-codex"~review~
role whose name contains the model~.routing.roles["review-SPARK"] = "gpt-5.6-luna"~review~review-gpt-5.3-codex-spark
provider role~.providers.codex.roles.reviewer = "SPARK"~review~reviewer
role object~.routing.roles.reviewer = {provider:"codex",model:"SPARK",note:"SPARK"}~review~reviewer
openai role object~.routing.roles.reviewer = {provider:"openai",model:"SPARK"}~review~reviewer
role object without provider~.routing.roles.reviewer = {model:"SPARK"}~review~reviewer
bare phase route~.routing.phases.review = "SPARK"~review~
bare tier~.cost_mode = "budget" | .tiers.budget.codex = "SPARK"~~
qualified tier~.cost_mode = "budget" | .tiers.budget.codex = "openai:SPARK"~~
object tier~.cost_mode = "budget" | .tiers.budget.codex = {capability:"codex:SPARK",reasoning:"low"}~~
SHAPES
configure
edit_config '.cost_mode = "budget" | .tiers.budget.codex = {capability:"codex:gpt-5.3-codex-spark",reasoning:"low"}'
spark_res="$(resolve_octopus_model codex codex '' '' tier-reasoning 2>/dev/null)" || spark_res=failed
[[ "$spark_res" == low ]] || spark_failures+="tier effort=[$spark_res] "
configure
edit_config '.cost_mode = "standard" | .tiers = {} | .routing = {} | .providers.codex.default = "/gpt-5.3-codex-spark"'
spark_res="$(resolve_octopus_model codex codex 2>/dev/null)" && spark_failures+="invalid path accepted=[$spark_res] "
[[ -z "$spark_failures" ]] && test_pass || test_fail "saved Spark settings did not resolve to Luna: $spark_failures"
test_summary
;;
*) printf 'Unknown C3b group: %s\n' "$group_name" >&2; exit 2 ;;
esac
