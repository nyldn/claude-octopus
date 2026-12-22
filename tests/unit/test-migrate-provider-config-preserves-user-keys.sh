#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=tests/unit/test-provider-registry.sh
source "$SCRIPT_DIR/test-provider-registry.sh"

group_migrate_provider_config_preserves_user_keys() {
    # Regression coverage: migrate_provider_config treated any providers.json
    # without "version": "3.0" as a legacy file and replaced it with a template,
    # keeping only .overrides and .routing.frontier. A hand-written config that
    # already used v3.0 keys lost .routing.features.review (so /octo:review fell
    # back to the command -v cascade on the next run) and provider sub-keys such
    # as .providers.agy.installed=false.
    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"

    test_suite "migrate_provider_config preserves keys it does not own"

    trap 'rm -rf "$TEST_TMP_DIR"' EXIT
    rm -rf "$TEST_TMP_DIR"
    mkdir -p "$TEST_TMP_DIR"

    fixture_file() {
        local name="$1"
        printf '%s\n' "$TEST_TMP_DIR/$name/.claude-octopus/config/providers.json"
    }

    write_fixture() {
        local name="$1" file
        file="$(fixture_file "$name")"
        mkdir -p "$(dirname "$file")"
        cat >"$file"
    }

    run_migration() {
        local name="$1"
        (
            log() { :; }
            HOME="$TEST_TMP_DIR/$name"
            source "$PROJECT_ROOT/scripts/lib/provider-routing.sh" >/dev/null 2>&1
            migrate_provider_config
        )
    }

    write_fixture versionless-v3 <<'JSON'
{"routing":{"features":{"review":["codex-standard","claude"]}},"providers":{"agy":{"installed":false}}}
JSON
    run_migration versionless-v3
    file="$(fixture_file versionless-v3)"

    test_case "versionless v3-shaped config is stamped 3.0"
    val="$(jq -r '.version' "$file")"
    [[ "$val" == "3.0" ]] && test_pass || test_fail "expected version 3.0, got: $val"

    test_case "routing.features.review participants survive the migration"
    val="$(jq -c '.routing.features.review' "$file")"
    [[ "$val" == '["codex-standard","claude"]' ]] && test_pass || test_fail "review participants lost: $val"

    test_case "providers.agy.installed=false survives next to the template defaults"
    if jq -e '.providers.agy.installed == false and .providers.agy.default == "Gemini 3.1 Pro (High)"' "$file" >/dev/null; then
        test_pass
    else
        test_fail "agy sub-keys not merged: $(jq -c '.providers.agy' "$file")"
    fi

    test_case "template defaults fill the keys the user did not set"
    if jq -e '.providers.codex.default == "gpt-6.2-sol" and .tiers.standard.claude == "default" and .overrides == {}' "$file" >/dev/null; then
        test_pass
    else
        test_fail "template defaults missing: $(jq -c . "$file")"
    fi

    test_case "a second migration pass leaves the migrated file byte-identical"
    before="$(cat "$file")"
    run_migration versionless-v3
    after="$(cat "$file")"
    [[ "$before" == "$after" ]] && test_pass || test_fail "second pass rewrote the file"

    write_fixture legacy-v2 <<'JSON'
{
  "version": "2.0",
  "providers": {"codex": {"model": "gpt-6.1-terra"}, "claude": {"default": "claude-opus-5"}},
  "routing": {
    "phases": {"review": "claude:opus"},
    "features": {"debate": ["claude", "codex"], "summarizer": ["codex"]},
    "frontier": {"codex": {"model": "gpt-6-astra"}}
  },
  "tiers": {"budget": {"codex": "spark"}},
  "overrides": {"codex": "gpt-5.6-luna"}
}
JSON
    run_migration legacy-v2
    file="$(fixture_file legacy-v2)"

    test_case "legacy codex.model still seeds codex.default"
    val="$(jq -r '.providers.codex.default' "$file")"
    [[ "$val" == "gpt-6.1-terra" ]] && test_pass || test_fail "expected gpt-6.1-terra, got: $val"

    test_case "user values win over template values at every depth"
    if jq -e '
    .version == "3.0" and
    .providers.claude.default == "claude-opus-5" and
    .providers.claude.budget == "claude-haiku-4.5" and
    .routing.phases.review == "claude:opus" and
    .routing.phases.deliver == "codex:default" and
    .tiers.budget.codex == "spark" and
    .tiers.budget.claude == "budget"
' "$file" >/dev/null; then
        test_pass
    else
        test_fail "template overwrote user values: $(jq -c . "$file")"
    fi

    test_case "overrides, frontier policy and feature participant lists are preserved"
    if jq -e '
    .overrides == {"codex": "gpt-5.6-luna"} and
    .routing.frontier.codex.model == "gpt-6-astra" and
    .routing.features.debate == ["claude", "codex"] and
    .routing.features.summarizer == ["codex"]
' "$file" >/dev/null; then
        test_pass
    else
        test_fail "user routing state lost: $(jq -c . "$file")"
    fi

    write_fixture malformed <<'JSON'
{"routing": {"features": {"review": ["codex"]}
JSON
    run_migration malformed
    file="$(fixture_file malformed)"

    test_case "a malformed config is left untouched instead of being replaced by the template"
    if [[ "$(cat "$file")" == '{"routing": {"features": {"review": ["codex"]}' ]] &&
        [[ -z "$(find "$(dirname "$file")" -name 'providers.json.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "malformed config was rewritten or temp files leaked: $(cat "$file")"
    fi

    write_fixture non-object <<'JSON'
["codex", "claude"]
JSON
    run_migration non-object
    file="$(fixture_file non-object)"

    test_case "a non-object config is left untouched"
    val="$(jq -c . "$file")"
    [[ "$val" == '["codex","claude"]' ]] && test_pass || test_fail "non-object config was rewritten: $val"

    write_fixture invalid-known-sections <<'JSON'
{"providers":[],"routing":"broken","tiers":false,"overrides":42}
JSON
    file="$(fixture_file invalid-known-sections)"
    before="$(cat "$file")"
    run_migration invalid-known-sections

    test_case "invalid known section types are left untouched"
    after="$(cat "$file")"
    if [[ "$after" == "$before" ]] &&
        [[ -z "$(find "$(dirname "$file")" -name 'providers.json.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "invalid known sections were stamped or rewritten: $after"
    fi

    write_fixture explicit-null-section <<'JSON'
{"providers":null,"custom":{"keep":true}}
JSON
    file="$(fixture_file explicit-null-section)"
    before="$(cat "$file")"
    run_migration explicit-null-section

    test_case "an explicitly null known section is left untouched"
    after="$(cat "$file")"
    if [[ "$after" == "$before" ]] &&
        [[ -z "$(find "$(dirname "$file")" -name 'providers.json.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "explicitly null section was stamped or rewritten: $after"
    fi

    test_summary
}

group_migrate_stale_gpt5_line() {
    # Regression coverage for #798: migrate_provider_config's stale-model rewrite
    # map (scripts/lib/provider-routing.sh) had cases for gpt-4o/o1/chatgpt-era
    # names but nothing for the gpt-5.x line, so an install pinned to an older
    # gpt-5.x point release (gpt-5.4, gpt-5.1-codex-max, ...) was never
    # recognised as stale and silently stayed on it forever, even though
    # CLAUDE.md and model-resolver.sh both document GPT-5.6 Sol as current.
    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"

    test_suite "migrate_provider_config gpt-5.x staleness (#798)"

    trap 'rm -rf "$TEST_TMP_DIR"' EXIT
    rm -rf "$TEST_TMP_DIR"
    mkdir -p "$TEST_TMP_DIR/home/.claude-octopus/config"
    CONFIG_FILE="$TEST_TMP_DIR/home/.claude-octopus/config/providers.json"

    # Reproduces the issue's "Evidence from a live machine" providers.json:
    # every codex slot pinned to gpt-5.4 (a real config from before the GPT-5.6
    # refresh, 972d9597, 2026-07-27). version:3.0 skips the unrelated structural
    # v3.0 migration block so only the stale-model rewrite loop is exercised.
    cat >"$CONFIG_FILE" <<'JSON'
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
    }' >"$fixture_file"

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
    # tier) and gpt-5.3-codex-spark (spark tier). The fix narrowed the case arm to
    # exact names. gpt-5.4-mini is still current and must NOT migrate. Codex has
    # since retired Spark, which has its own migration below.
    assert_current_tier_variant_is_untouched() {
        local current_model="$1"
        local fixture_home="$TEST_TMP_DIR/home-untouched-$current_model"
        local fixture_file="$fixture_home/.claude-octopus/config/providers.json"

        mkdir -p "$(dirname "$fixture_file")"
        jq -n --arg model "$current_model" '{
      version: "3.0",
      providers: {codex: {default: $model}},
      phases: {}, roles: {}, tiers: {}, overrides: {}
    }' >"$fixture_file"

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

    for current_model in gpt-5.4-mini; do
        assert_current_tier_variant_is_untouched "$current_model"
    done

    test_case "retired Codex Spark moves to Luna in every Codex slot, tier and route"
    spark_home="$TEST_TMP_DIR/home-spark"
    spark_file="$spark_home/.claude-octopus/config/providers.json"
    mkdir -p "$(dirname "$spark_file")"
    cat >"$spark_file" <<'JSON'
{
  "version": "3.0",
  "providers": {
    "codex": {"default": "gpt-5.3-codex-spark", "spark": "gpt-5.3-codex-spark", "mini": "gpt-5.4-mini"},
    "opencode": {"default": "gpt-5.3-codex-spark"}
  },
  "routing": {
    "phases": {"ink": "codex:gpt-5.3-codex-spark", "probe": "codex:spark"},
    "roles": {"reviewer": {"provider": "codex", "model": "gpt-5.3-codex-spark"}}
  },
  "tiers": {"budget": {"codex": "gpt-5.3-codex-spark"}, "standard": {"codex": "codex:gpt-5.3-codex-spark"},
            "premium": {"codex": {"model": "gpt-5.3-codex-spark", "reasoning": "low"}}},
  "overrides": {"codex": "gpt-5.3-codex-spark"}, "note": "kept"
}
JSON
    (
        log() { :; }
        HOME="$spark_home"
        source "$PROJECT_ROOT/scripts/lib/provider-routing.sh" >/dev/null 2>&1
        migrate_provider_config
    )
    if jq -e '.providers.codex.default == "gpt-5.6-luna" and .providers.codex.spark == "gpt-5.6-luna"
        and .providers.codex.mini == "gpt-5.4-mini" and .providers.opencode.default == "gpt-5.3-codex-spark"
        and .routing.phases == {"ink": "codex:gpt-5.6-luna", "probe": "codex:spark"}
        and .routing.roles.reviewer == {"provider": "codex", "model": "gpt-5.6-luna"}
        and .tiers.budget.codex == "gpt-5.6-luna" and .tiers.standard.codex == "codex:gpt-5.6-luna"
        and .tiers.premium.codex == {"model": "gpt-5.6-luna", "reasoning": "low"}
        and .overrides.codex == "gpt-5.6-luna" and .note == "kept"' "$spark_file" >/dev/null; then
        test_pass
    else
        test_fail "saved Spark settings were not migrated: $(jq -c . "$spark_file")"
    fi

    test_case "legacy gemini provider config migrates one-way to agy"
    legacy_val="$(jq -r '.providers.gemini // "missing"' "$CONFIG_FILE")"
    agy_val="$(jq -r '.providers.agy.default' "$CONFIG_FILE")"
    [[ "$legacy_val" == "missing" && "$agy_val" == "Gemini 3.1 Pro (High)" ]] && test_pass ||
        test_fail "expected gemini removal and the AGY default, got gemini=$legacy_val agy=$agy_val"

    # Known, deliberately out-of-scope gap this fix does NOT close: the capability
    # slots (spark, reasoning, large_context) migrate only the retiring GPT-5.6 IDs.
    # Those slots may contain deliberate older pins, so only known unsupported
    # values move. Documented so future widening updates this
    # assertion instead of silently leaving it stale itself.
    test_case "older reasoning and large_context pins are NOT migrated"
    val="$(jq -r '.providers.codex.reasoning + "|" + .providers.codex.large_context' "$CONFIG_FILE")"
    [[ "$val" == "o1-preview|gpt-5.4" ]] && test_pass || test_fail "expected o1-preview|gpt-5.4 (untouched), got: $val"

    test_case "an older codex.spark pin is NOT migrated"
    val="$(jq -r '.providers.codex.spark' "$CONFIG_FILE")"
    [[ "$val" == "gpt-5.4" ]] && test_pass || test_fail "expected gpt-5.4 (older capability pins stay untouched), got: $val"

    # A second config, already on the current GPT-6.x defaults, must not be rewritten.
    CONFIG_FILE2="$TEST_TMP_DIR/home2/.claude-octopus/config/providers.json"
    mkdir -p "$(dirname "$CONFIG_FILE2")"
    cat >"$CONFIG_FILE2" <<'JSON'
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
    cat >"$CONFIG_FILE3" <<'JSON'
{
  "version": "3.0",
  "providers": { "codex": { "default": "gpt-5.6-sol", "fallback": "gpt-5.6-terra", "mini": "gpt-5.6-luna",
                            "spark": "gpt-5.6-terra", "reasoning": "gpt-5.6-sol", "large_context": "gpt-5.6-sol" } },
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
    and .providers.codex.reasoning == "gpt-6.2-sol" and .providers.codex.large_context == "gpt-6.2-sol"
    and .providers.codex.spark == "gpt-6.1-terra"' "$CONFIG_FILE3" >/dev/null; then
        test_pass
    else
        test_fail "unexpected migration: $(jq -c '.providers.codex, .overrides' "$CONFIG_FILE3")"
    fi

    test_case "a failed write is reported instead of claimed as an update"
    locked_dir="$TEST_TMP_DIR/home5/.claude-octopus/config"
    mkdir -p "$locked_dir"
    printf '%s\n' '{"version": "3.0", "providers": {"codex": {"default": "gpt-5.6-sol"}}}' >"$locked_dir/providers.json"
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
        if [[ "$val" == "gpt-5.6-sol" && "$migration_log" == *"Could not update"* &&
            "$migration_log" != *"with current model names"* ]]; then
            test_pass
        else
            test_fail "expected an unchanged file and a write warning; file=$val log=$migration_log"
        fi
    fi
    chmod 0755 "$locked_dir"

    test_summary
}

run_provider_suite "$@" -- \
    group_migrate_provider_config_preserves_user_keys \
    group_migrate_stale_gpt5_line
