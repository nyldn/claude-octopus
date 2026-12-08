#!/usr/bin/env bash
# tests/unit/test-migrate-stale-gpt5-line.sh
# Regression coverage for #798: migrate_provider_config's stale-model rewrite
# map (scripts/lib/provider-routing.sh) had cases for gpt-4o/o1/chatgpt-era
# names but nothing for the gpt-5.x line, so an install pinned to an older
# gpt-5.x point release (gpt-5.4, gpt-5.1-codex-max, ...) was never
# recognised as stale and silently stayed on it forever, even though
# CLAUDE.md and model-resolver.sh both document GPT-5.6 Sol as current.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "migrate_provider_config gpt-5.x staleness (#798)"

TEST_TMP_DIR="${TEST_TMP_DIR:-/tmp/octopus-tests-$$}"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT
rm -rf "$TEST_TMP_DIR"
mkdir -p "$TEST_TMP_DIR/home/.claude-octopus/config"
CONFIG_FILE="$TEST_TMP_DIR/home/.claude-octopus/config/providers.json"

# Reproduces the issue's "Evidence from a live machine" providers.json:
# every codex slot pinned to gpt-5.4 (a real config from before the GPT-5.6
# refresh, 972d9597, 2026-07-27). version:3.0 skips the unrelated structural
# v3.0 migration block so only the stale-model rewrite loop is exercised.
cat > "$CONFIG_FILE" <<'JSON'
{
  "version": "3.0",
  "providers": {
    "codex": {
      "default": "gpt-5.4",
      "fallback": "gpt-5.4",
      "spark": "gpt-5.4",
      "mini": "gpt-5-codex-mini",
      "reasoning": "o1-preview",
      "large_context": "gpt-5.4"
    },
    "gemini": { "default": "gemini-3.1-pro-preview" }
  },
  "phases": {}, "roles": {}, "tiers": {}, "overrides": {}
}
JSON

run_migration_in_subshell() {
    # migrate_provider_config memoizes via _PROVIDER_CONFIG_MIGRATED and is
    # meant to run once per process — a fresh subshell per invocation avoids
    # that guard masking a second call.
    (
        log() { :; }
        HOME="$TEST_TMP_DIR/home"
        source "$PROJECT_ROOT/scripts/lib/provider-routing.sh" >/dev/null 2>&1
        migrate_provider_config
    )
}

run_migration_in_subshell

test_case "stale codex.default (gpt-5.4) migrates to the current default"
val="$(jq -r '.providers.codex.default' "$CONFIG_FILE")"
[[ "$val" == "gpt-6.2-sol" ]] && test_pass || test_fail "expected gpt-6.2-sol, got: $val"

test_case "stale codex.fallback (gpt-5.4) migrates to the current default"
val="$(jq -r '.providers.codex.fallback' "$CONFIG_FILE")"
[[ "$val" == "gpt-6.2-sol" ]] && test_pass || test_fail "expected gpt-6.2-sol, got: $val"

test_case "unsupported codex.mini migrates to the current budget model"
val="$(jq -r '.providers.codex.mini' "$CONFIG_FILE")"
[[ "$val" == "gpt-5.6-luna" ]] && test_pass || test_fail "expected gpt-5.6-luna, got: $val"

assert_stale_model_migrates() {
    local stale_model="$1"
    local fixture_home="$TEST_TMP_DIR/home-$stale_model"
    local fixture_file="$fixture_home/.claude-octopus/config/providers.json"

    mkdir -p "$(dirname "$fixture_file")"
    jq -n --arg model "$stale_model" '{
      version: "3.0",
      providers: {codex: {default: $model}},
      phases: {}, roles: {}, tiers: {}, overrides: {}
    }' > "$fixture_file"

    (
        log() { :; }
        HOME="$fixture_home"
        source "$PROJECT_ROOT/scripts/lib/provider-routing.sh" >/dev/null 2>&1
        migrate_provider_config
    )

    test_case "stale codex.default ($stale_model) migrates to the current default"
    val="$(jq -r '.providers.codex.default' "$fixture_file")"
    [[ "$val" == "gpt-6.2-sol" ]] && test_pass || test_fail "expected gpt-6.2-sol, got: $val"
}

for stale_model in gpt-5.5 gpt-5.5-pro gpt-5.4-pro gpt-5.3-codex gpt-5.2-codex gpt-5.1-codex-max; do
    assert_stale_model_migrates "$stale_model"
done

# Regression for a review finding on this fix (#807): the first pass used
# gpt-5.4*/gpt-5.3-codex* wildcards, which also matched gpt-5.4-mini (budget
# tier) and gpt-5.3-codex-spark (spark tier) — still-current, differently
# tiered models a user may have deliberately pinned, not stale defaults. The
# fix narrowed the case arm to exact names; these must NOT migrate.
assert_current_tier_variant_is_untouched() {
    local current_model="$1"
    local fixture_home="$TEST_TMP_DIR/home-untouched-$current_model"
    local fixture_file="$fixture_home/.claude-octopus/config/providers.json"

    mkdir -p "$(dirname "$fixture_file")"
    jq -n --arg model "$current_model" '{
      version: "3.0",
      providers: {codex: {default: $model}},
      phases: {}, roles: {}, tiers: {}, overrides: {}
    }' > "$fixture_file"

    (
        log() { :; }
        HOME="$fixture_home"
        source "$PROJECT_ROOT/scripts/lib/provider-routing.sh" >/dev/null 2>&1
        migrate_provider_config
    )

    test_case "current tier variant ($current_model) is NOT migrated"
    val="$(jq -r '.providers.codex.default' "$fixture_file")"
    [[ "$val" == "$current_model" ]] && test_pass || test_fail "expected $current_model (unchanged), got: $val"
}

for current_model in gpt-5.4-mini gpt-5.3-codex-spark; do
    assert_current_tier_variant_is_untouched "$current_model"
done

test_case "legacy gemini provider config migrates one-way to agy"
legacy_val="$(jq -r '.providers.gemini // "missing"' "$CONFIG_FILE")"
agy_val="$(jq -r '.providers.agy.default' "$CONFIG_FILE")"
[[ "$legacy_val" == "missing" && "$agy_val" == "Gemini 3.1 Pro (High)" ]] && test_pass || \
    test_fail "expected gemini removal and the AGY default, got gemini=$legacy_val agy=$agy_val"

# Known, deliberately out-of-scope gap this fix does NOT close: stale_paths
# still omits codex.spark, and reasoning/large_context migrate only the retiring
# GPT-5.6 IDs. Those slots may contain deliberate supported pins, so only known
# unsupported generated defaults are migrated here. Documented so future widening updates this
# assertion instead of silently leaving it stale itself.
test_case "older reasoning and large_context pins are NOT migrated"
val="$(jq -r '.providers.codex.reasoning + "|" + .providers.codex.large_context' "$CONFIG_FILE")"
[[ "$val" == "o1-preview|gpt-5.4" ]] && test_pass || test_fail "expected o1-preview|gpt-5.4 (untouched), got: $val"

test_case "codex.spark is NOT migrated (stale_paths doesn't cover it — known gap, not this fix's scope)"
val="$(jq -r '.providers.codex.spark' "$CONFIG_FILE")"
[[ "$val" == "gpt-5.4" ]] && test_pass || test_fail "expected gpt-5.4 (still untouched — if this now migrates, stale_paths grew; update this test), got: $val"

# A second config, already on the current GPT-6.x defaults, must not be rewritten.
CONFIG_FILE2="$TEST_TMP_DIR/home2/.claude-octopus/config/providers.json"
mkdir -p "$(dirname "$CONFIG_FILE2")"
cat > "$CONFIG_FILE2" <<'JSON'
{
  "version": "3.0",
  "providers": { "codex": { "default": "gpt-6.2-sol", "fallback": "gpt-6.1-terra" } },
  "phases": {}, "roles": {}, "tiers": {}, "overrides": {}
}
JSON
(
    log() { :; }
    HOME="$TEST_TMP_DIR/home2"
    source "$PROJECT_ROOT/scripts/lib/provider-routing.sh" >/dev/null 2>&1
    migrate_provider_config
)

test_case "already-current codex.default (gpt-6.2-sol) is left untouched"
val="$(jq -r '.providers.codex.default' "$CONFIG_FILE2")"
[[ "$val" == "gpt-6.2-sol" ]] && test_pass || test_fail "expected gpt-6.2-sol (unchanged), got: $val"

test_case "already-current codex.fallback (gpt-6.1-terra) is left untouched"
val="$(jq -r '.providers.codex.fallback' "$CONFIG_FILE2")"
[[ "$val" == "gpt-6.1-terra" ]] && test_pass || test_fail "expected gpt-6.1-terra (unchanged), got: $val"

# Codex retires GPT-5.6 Sol and Terra on 2026-12-23. Saved defaults move to the
# replacements; GPT-5.6 Luna is still current and stays.
CONFIG_FILE3="$TEST_TMP_DIR/home3/.claude-octopus/config/providers.json"
mkdir -p "$(dirname "$CONFIG_FILE3")"
cat > "$CONFIG_FILE3" <<'JSON'
{
  "version": "3.0",
  "providers": { "codex": { "default": "gpt-5.6-sol", "fallback": "gpt-5.6-terra", "mini": "gpt-5.6-luna",
                            "reasoning": "gpt-5.6-sol", "large_context": "gpt-5.6-sol" } },
  "phases": {}, "roles": {}, "tiers": {}, "overrides": { "codex": "gpt-5.6" }
}
JSON
(
    log() { :; }
    HOME="$TEST_TMP_DIR/home3"
    source "$PROJECT_ROOT/scripts/lib/provider-routing.sh" >/dev/null 2>&1
    migrate_provider_config
)

test_case "retiring GPT-5.6 Sol and Terra saves move to GPT-6.2 Sol and GPT-6.1 Terra"
if jq -e '.providers.codex.default == "gpt-6.2-sol" and .providers.codex.fallback == "gpt-6.1-terra"
    and .providers.codex.mini == "gpt-5.6-luna" and .overrides.codex == "gpt-6.2-sol"
    and .providers.codex.reasoning == "gpt-6.2-sol" and .providers.codex.large_context == "gpt-6.2-sol"' "$CONFIG_FILE3" >/dev/null; then
    test_pass
else
    test_fail "unexpected migration: $(jq -c '.providers.codex, .overrides' "$CONFIG_FILE3")"
fi

test_case "a failed write is reported instead of claimed as an update"
locked_dir="$TEST_TMP_DIR/home5/.claude-octopus/config"
mkdir -p "$locked_dir"
printf '%s\n' '{"version": "3.0", "providers": {"codex": {"default": "gpt-5.6-sol"}}}' > "$locked_dir/providers.json"
chmod 0555 "$locked_dir"
if [[ -w "$locked_dir" ]]; then
    test_skip "running with write access to a read-only directory (root)"
else
    migration_log="$(
        log() { printf '%s %s\n' "$1" "$2"; }
        HOME="$TEST_TMP_DIR/home5"
        unset OCTOPUS_PROVIDERS_CONFIG
        source "$PROJECT_ROOT/scripts/lib/provider-routing.sh" >/dev/null 2>&1
        migrate_provider_config 2>/dev/null
    )"
    val="$(jq -r '.providers.codex.default' "$locked_dir/providers.json")"
    if [[ "$val" == "gpt-5.6-sol" && "$migration_log" == *"Could not update"* \
        && "$migration_log" != *"with current model names"* ]]; then
        test_pass
    else
        test_fail "expected an unchanged file and a write warning; file=$val log=$migration_log"
    fi
fi
chmod 0755 "$locked_dir"

test_summary
