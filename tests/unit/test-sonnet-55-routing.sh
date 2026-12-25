#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=tests/unit/test-provider-registry.sh
source "$SCRIPT_DIR/test-provider-registry.sh"

group_sonnet_55_routing() {
    # Offline dispatch coverage for the Sonnet 5.5 host migration.
    set -euo pipefail
    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Sonnet 5.5 routing"
    log() { :; }
    export PLUGIN_DIR="$PROJECT_ROOT" _BARE_OPT="" OCTOPUS_PLATFORM=Linux
    source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    source "$PROJECT_ROOT/scripts/lib/agents.sh"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    # Managed settings on this machine must not decide the results.
    sed -e "s#/etc/claude-code/#$TEST_TMP_DIR/managed/#g" \
        -e "s#/Library/Application Support/ClaudeCode/#$TEST_TMP_DIR/managed-mac/#g" \
        -e "s#\${BASH_SOURCE\[0\]%/\*}#$PROJECT_ROOT/scripts/lib#g" \
        "$PROJECT_ROOT/scripts/lib/providers.sh" > "$TEST_TMP_DIR/providers.sh"
    eval "$(sed -n '/^_octo_claude_worker_models() {/,/^}/p; /^detect_claude_code_version() {/,/^}/p' "$TEST_TMP_DIR/providers.sh")"
    export TMPDIR="$TEST_TMP_DIR" CLAUDE_CODE_SESSION="sonnet55-$$"
    export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json"
    printf '%s\n' '{"version":"3.0","providers":{}}' >"$OCTOPUS_PROVIDERS_CONFIG"
    export SUPPORTS_SDK_MODEL_CAPS=true SUPPORTS_EFFORT_COMMAND=true SUPPORTS_EFFORT_CLI_FLAG=true SUPPORTS_XHIGH_EFFORT=true
    unset OCTOPUS_CLAUDE_MODEL OCTOPUS_COST_MODE OCTOPUS_ROUTING_POLICY OCTOPUS_EFFORT_OVERRIDE

    fake_bin="$TEST_TMP_DIR/bin"
    mkdir -p "$fake_bin"
    cat >"$fake_bin/claude" <<'EOF'
#!/usr/bin/env bash
if [[ "${1:-}" == "--version" ]]; then
    [[ -z "${LAUNCHER_FAILS:-}" ]] || exit 1
    printf '%s (Claude Code)\n' "${OCTOPUS_TEST_VERSION:-2.1.286}"
else
    printf '%s\n' "$@" > "$OCTOPUS_TEST_CAPTURE"
    cat > "$OCTOPUS_TEST_PROMPT"
fi
EOF
    chmod +x "$fake_bin/claude"
    export PATH="$fake_bin:$PATH" OCTOPUS_TEST_CAPTURE="$TEST_TMP_DIR/argv" OCTOPUS_TEST_PROMPT="$TEST_TMP_DIR/prompt"

    detected_sonnet() {
        (
            set +u
            export SUPPORTS_CLAUDE_5_6=false SUPPORTS_OPUS_5_5=false SUPPORTS_SONNET_5_5=false SUPPORTS_SONNET_5=false OCTOPUS_HOST=claude CLAUDE_CODE_VERSION=""
            export OCTOPUS_TEST_VERSION="$1" OCTOPUS_SKIP_PROVIDER_PROBES="${3:-true}"
            detect_claude_code_version >/dev/null 2>&1 || true
            "${2:-sonnet_default_model}"
        )
    }
    test_case "detected Claude Code versions select each Claude release only at its floor"
    if [[ "$(detected_sonnet 2.1.354)" == claude-sonnet-5-6 &&
    "$(detected_sonnet 2.1.353)" == claude-sonnet-5-5 &&
    "$(detected_sonnet 2.1.354 opus_default_model)" == claude-opus-5-6 &&
    "$(detected_sonnet 2.1.353 opus_default_model)" == claude-opus-5-5 &&
    "$(OCTOPUS_OPUS_MODEL=claude-opus-5-5 detected_sonnet 2.1.354 opus_default_model)" == claude-opus-5-5 &&
    "$(detected_sonnet 2.1.284)" == claude-sonnet-5-5 &&
    "$(detected_sonnet 2.1.283)" == claude-sonnet-5 &&
    "$(detected_sonnet 2.1.196)" == claude-sonnet-4.6 ]]; then
        test_pass
    else
        test_fail "Sonnet model selection ignored the installed version"
    fi

    export SUPPORTS_SONNET_5_5=true SUPPORTS_SONNET_5=true SUPPORTS_OPUS_5_5=true SUPPORTS_OPUS_5=true
    run_dispatch() {
        local command
        command="$(get_agent_command "$1" develop "${2:-synthesizer}")"
        local -a argv
        read -r -a argv <<<"$command"
        printf '%s' 'fixture prompt' | "${argv[@]}"
    }
    test_case "actual CLI dispatch receives current Sonnet and an explicit effort pin"
    if OCTOPUS_CLAUDE_REASONING=medium run_dispatch claude-sonnet &&
        grep -Fxq claude-sonnet-5-5 "$OCTOPUS_TEST_CAPTURE" &&
        grep -Fxq medium "$OCTOPUS_TEST_CAPTURE" &&
        [[ "$(cat "$OCTOPUS_TEST_PROMPT")" == 'fixture prompt' ]]; then
        test_pass
    else
        test_fail "Sonnet model or effort did not reach the executable"
    fi

    test_case "Claude 5.6 is dispatched by default and the documented 5.5 pins restore 5.5"
    if ( export SUPPORTS_CLAUDE_5_6=true
         run_dispatch claude-sonnet && grep -Fxq claude-sonnet-5-6 "$OCTOPUS_TEST_CAPTURE" &&
         run_dispatch claude-opus && grep -Fxq claude-opus-5-6 "$OCTOPUS_TEST_CAPTURE" &&
         OCTOPUS_CLAUDE_MODEL=claude-sonnet-5-5 run_dispatch claude-sonnet && grep -Fxq claude-sonnet-5-5 "$OCTOPUS_TEST_CAPTURE" &&
         OCTOPUS_OPUS_MODEL=claude-opus-5-5 run_dispatch claude-opus && grep -Fxq claude-opus-5-5 "$OCTOPUS_TEST_CAPTURE" ); then
        test_pass
    else
        test_fail "Claude 5.6 default or 5.5 pin did not reach the executable: $(tr '\n' ' ' < "$OCTOPUS_TEST_CAPTURE")"
    fi

    test_case "saved provider model and effort pins survive the standard-model migration"
    printf '%s\n' '{"version":"3.0","providers":{"claude":{"default":"claude-sonnet-5","reasoning_effort":"low"}}}' >"$OCTOPUS_PROVIDERS_CONFIG"
    if run_dispatch claude && grep -Fxq claude-sonnet-5 "$OCTOPUS_TEST_CAPTURE" &&
        grep -Fxq low "$OCTOPUS_TEST_CAPTURE"; then
        test_pass
    else
        test_fail "saved Claude model or effort pin was replaced"
    fi
    export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/empty-reset.json"
    printf '%s\n' '{"version":"3.0","providers":{}}' >"$OCTOPUS_PROVIDERS_CONFIG"

    test_case "a fresh config follows the installed CLI, and a saved Opus pin reaches dispatch"
    if ( export SUPPORTS_CLAUDE_5_6=true HOME="$TEST_TMP_DIR/fresh-home"
         mkdir -p "$HOME"; unset OCTOPUS_PROVIDERS_CONFIG
         bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" list >/dev/null 2>&1
         config="$HOME/.claude-octopus/config/providers.json"
         save() { jq "$1" "$config" > "$config.tmp" && mv "$config.tmp" "$config"; }
         for mode in standard premium; do
             export OCTOPUS_COST_MODE="$mode"
             run_dispatch claude-opus && grep -Fxq claude-opus-5-6 "$OCTOPUS_TEST_CAPTURE" &&
             [[ "$(get_agent_model claude-opus)" == claude-opus-5-6 ]] || exit 1
         done
         OCTOPUS_COST_MODE=standard run_dispatch claude-sonnet && grep -Fxq claude-sonnet-5-6 "$OCTOPUS_TEST_CAPTURE" &&
         [[ "$(OCTOPUS_COST_MODE=premium get_agent_model claude)" == claude-opus-5-6 ]] &&
         save '.providers.claude.opus = "claude-opus-5"' && # An old setup default.
         run_dispatch claude-opus && grep -Fxq claude-opus-5-6 "$OCTOPUS_TEST_CAPTURE" &&
         [[ "$(OCTOPUS_COST_MODE=premium OCTOPUS_OPUS_MODEL=claude-opus-4.8 get_agent_model claude)" == claude-opus-4.8 ]] &&
         [[ "$(OCTOPUS_COST_MODE=premium OCTOPUS_OPUS_MODEL=claude-fable-5-1 get_agent_model claude)" == claude-fable-5-1 ]] &&
         save '.providers.claude.opus_model = "claude-opus-4.7"' &&
         [[ "$(get_agent_model claude-opus)" == claude-opus-4.7 ]] &&
         save '.providers.claude.opus = "claude-opus-4-8"' &&
         [[ "$(get_agent_model claude-opus) $(OCTOPUS_COST_MODE=premium get_agent_model claude)" == "claude-opus-4.8 claude-opus-4.8" ]] &&
         ( export OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-sonnet-5-5,claude-opus-4-8
           [[ "$(get_agent_command claude-opus 2>/dev/null)" == *"--model claude-opus-4"[.-]"8 "* ]] &&
           [[ "$(OCTOPUS_COST_MODE=premium get_agent_model claude 2>/dev/null)" == claude-opus-4.8 ]] ) &&
         save '.providers.claude.opus = "claude-opus-5"' &&
         OCTOPUS_COST_MODE=standard &&
         save '.providers.claude.reasoning_effort = "high" | .tiers.standard.claude = {capability: "default", reasoning: "low"}' &&
         run_dispatch claude-sonnet && grep -Fxq claude-sonnet-5-6 "$OCTOPUS_TEST_CAPTURE" && grep -Fxq low "$OCTOPUS_TEST_CAPTURE" &&
         bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set claude.opus claude-opus-5 >/dev/null 2>&1 &&
         run_dispatch claude-opus && grep -Fxq claude-opus-5 "$OCTOPUS_TEST_CAPTURE" &&
         [[ "$(OCTOPUS_COST_MODE=premium get_agent_model claude)" == claude-opus-5 ]] &&
         [[ "$(save '.providers.claude.default = "default"'; get_agent_model claude)" == default ]] &&
         save 'del(.providers.claude.default)' &&
         bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" set claude.opus claude:claude-opus-5-5 >/dev/null 2>&1 &&
         [[ "$(jq -c '.providers.claude | [.opus, .opus_model]' "$config")" == '["claude-opus-5-5","claude-opus-5"]' ]] &&
         run_dispatch claude-opus && grep -Fxq claude-opus-5-5 "$OCTOPUS_TEST_CAPTURE" &&
         [[ "$(get_agent_model claude-opus)" == claude-opus-5-5 ]] &&
         save '.tiers.premium.claude = "opus_model"' &&
         [[ "$(OCTOPUS_COST_MODE=premium get_agent_model claude)" == claude-opus-5 ]] &&
         [[ "$(OCTOPUS_COST_MODE=premium OCTOPUS_OPUS_MODEL=claude-opus-4.8 get_agent_model claude)" == claude-opus-4.8 ]] &&
         [[ "$(save '.providers.claude.opus = "claude-opus-5-5\ninvalid" | .tiers.premium.claude = "opus"'; OCTOPUS_COST_MODE=premium get_agent_model claude)" == claude-opus-5 ]] &&
         [[ "$(OCTOPUS_COST_MODE=premium OCTOPUS_OPUS_MODEL=claude-fable-5-1 OCTOPUS_CLAUDE_REASONING=max get_agent_command claude 2>/dev/null)" == *"claude-fable-5-1"*"--effort high"* ]] &&
         [[ "$(OCTOPUS_COST_MODE=premium OCTOPUS_OPUS_MODEL=claude-fable-5-1 OCTOPUS_CLAUDE_REASONING=ultra get_agent_command claude 2>/dev/null)" == *"--effort high"* ]] &&
         export OCTOPUS_FABLE5_MAX_INPUT_BYTES=10 &&
         [[ "$(OCTOPUS_COST_MODE=premium OCTOPUS_OPUS_MODEL=claude-fable-5-1 OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-fable-5-1,claude-opus-4.8-fast,claude-sonnet-5-5 get_agent_command claude "" "" 11 2>/dev/null)" == *"--model claude-sonnet-5-5 "* ]] &&
         [[ "$(OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5-1 OCTOPUS_CLAUDE_SDK_ALLOWED_MODELS=claude-fable-5-1,claude-opus-5 OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-sonnet-5-5 get_agent_command claude-sdk "" "" 11 2>/dev/null)" == *"OCTOPUS_CLAUDE_SDK_MODEL=claude-opus-5 "* ]] &&
         [[ "$(OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5-1 OCTOPUS_CLAUDE_SDK_ALLOWED_MODELS=claude-fable-5-1,default,sonnet get_agent_command claude-sdk "" "" 11 2>/dev/null)" == *"OCTOPUS_CLAUDE_SDK_MODEL=default "* ]] &&
         [[ "$(OCTOPUS_CLAUDE_SDK_ALLOWED_MODELS=default get_agent_command claude-sdk 2>/dev/null)" == *"OCTOPUS_CLAUDE_SDK_MODEL=default "* ]] &&
         [[ "$(OCTOPUS_CLAUDE_ALLOWED_MODELS=tenant-fable-team-sonnet get_agent_command claude-opus 2>/dev/null)" == *"--model tenant-fable-team-sonnet "* ]] &&
         [[ "$(octo_dispatch_command_model "$(OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5.1 get_agent_command claude-sdk "" "" 11 2>/dev/null)" claude-fable-5.1)" == claude-opus-5 ]] &&
         fallback_command="$(SUPPORTS_CLAUDE_5_6=true OCTOPUS_COST_MODE=standard OCTOPUS_CLAUDE_ALLOWED_MODELS=$'claude-sonnet-5-5\nclaude-sonnet-5,claude-opus-5-5' get_agent_command claude-sonnet 2>/dev/null)" &&
         [[ "$fallback_command" == *"--model claude-opus-5-5 "* ]] &&
         vertex="$(SUPPORTS_CLAUDE_5_6=true OCTOPUS_COST_MODE=standard OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-haiku-4-5@20251001 get_agent_command claude-sonnet review code-reviewer 2>/dev/null)" &&
         [[ "$vertex" == *"--model claude-haiku-4-5@20251001 "* ]] && validate_agent_command "$vertex" >/dev/null 2>&1 &&
         [[ "$(OCTOPUS_OPUS_MODEL=claude-opus-5.6 OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-sonnet-5-5,claude-opus-5-5 get_agent_command claude-opus 2>/dev/null)" == *"--model claude-opus-5-5 "* ]] &&
         [[ "$(OCTOPUS_COST_MODE=premium OCTOPUS_OPUS_MODEL=claude-opus-5-5 get_agent_model claude) $(OCTOPUS_COST_MODE=premium OCTOPUS_OPUS_MODEL=claude_opus_5_5 get_agent_model claude)" == "claude-opus-5-5 claude_opus_5_5" ]] &&
         validate_agent_command "$(OCTOPUS_CLAUDE_SDK_MODEL=default get_agent_command claude-sdk:default 2>/dev/null)" >/dev/null 2>&1 &&
         [[ "$(OCTOPUS_CLAUDE_SDK_MODEL=default get_agent_command claude-sdk:default 2>/dev/null)" == *"OCTOPUS_CLAUDE_SDK_MODEL=default "* ]] &&
         ! OCTOPUS_COST_MODE=premium OCTOPUS_OPUS_MODEL=claude-fable-5-1 OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-fable-5-1 get_agent_command claude "" "" 11 >/dev/null 2>&1 &&
         [[ "$(OCTOPUS_OPUS_MODEL=claude-fable-5-1 OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-fable-5-1,claude-sonnet-5-5 get_agent_command claude-opus "" "" 11 2>/dev/null)" == *"--model claude-sonnet-5-5 "* ]] &&
         ! OCTOPUS_OPUS_MODEL=claude-fable-5-1 OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-fable-5-1 get_agent_command claude-opus "" "" 11 >/dev/null 2>&1 &&
         unset OCTOPUS_FABLE5_MAX_INPUT_BYTES &&
         [[ "$(OCTOPUS_OPUS_MODEL=claude-fable-5.1 OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-fable-5-1 get_agent_command claude-opus develop architect 100 2>/dev/null)" == *"--model claude-fable-5-1 "* ]] &&
         [[ "$(OCTOPUS_CLAUDE_MODEL=claude-fable-5-1 OCTOPUS_CLAUDE_REASONING=max get_agent_command claude-sonnet 2>/dev/null)" == *"claude-fable-5-1"*"--effort high"* ]] &&
         ! OCTOPUS_OPUS_MODEL=claude-fable-5-1 OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-fable-5-1 get_agent_command claude-opus review security-auditor >/dev/null 2>&1 &&
         [[ "$(OCTOPUS_COST_MODE=premium OCTOPUS_OPUS_MODEL=claude-fable-5-1 OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-fable-5-1,claude-sonnet-5-5 get_agent_command claude review security-auditor 2>/dev/null)" == *"--model claude-sonnet-5-5 "* ]] &&
         save '.providers.claude.opus = "claude-opus-5-5" | .tiers.premium.claude = "opus_model" | del(.providers.claude.opus_model)' &&
         [[ "$(OCTOPUS_COST_MODE=premium get_agent_model claude)" == claude-opus-5-5 ]] &&
         [[ "$(OCTOPUS_CLAUDE_MODEL=claude-sonnet-5-5 OCTOPUS_OPUS_MODEL=claude-opus-4.8 get_agent_model claude-opus)" == claude-opus-4.8 ]] ); then
        test_pass
    else
        test_fail "fresh or saved Claude settings did not reach dispatch: $(tr '\n' ' ' < "$OCTOPUS_TEST_CAPTURE")"
    fi

    test_case "a model that could not be saved is not reported as saved"
    mkdir -p "$TEST_TMP_DIR/save-home/bin"
    printf '#!/usr/bin/env bash\nexit 1\n' > "$TEST_TMP_DIR/save-home/bin/mv"
    chmod +x "$TEST_TMP_DIR/save-home/bin/mv"
    save_ok=true
    for args in "set claude.opus claude-opus-5" "set claude claude-sonnet-5-5" "set claude claude-sonnet-5-5 --session"; do
        # shellcheck disable=SC2086 # Each entry is a list of plain words.
        if output="$(unset OCTOPUS_PROVIDERS_CONFIG
            export HOME="$TEST_TMP_DIR/save-home"
            bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" list >/dev/null 2>&1
            PATH="$HOME/bin:$PATH" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" $args 2>&1)" ||
           [[ "$output" != *"Could not save"* || "$output" == *"Set "* ]]; then
            save_ok=false
        fi
    done
    # An empty file gives jq nothing to write.
    : > "$TEST_TMP_DIR/save-home/.claude-octopus/config/providers.json"
    for args in "set claude.opus claude-opus-5-5" "route develop claude-sonnet-5-5" "tier premium claude claude:opus" "reset claude" "mode premium"; do
        # shellcheck disable=SC2086
        ! output="$(unset OCTOPUS_PROVIDERS_CONFIG
            HOME="$TEST_TMP_DIR/save-home" bash "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" $args 2>&1)" ||
            save_ok=false
    done
    if [[ "$save_ok" == true ]]; then
        test_pass
    else
        test_fail "a failed save was reported as a success: $output"
    fi

    test_case "Claude 5.6 follows the configured worker and stays off on Bedrock"
    cat >"$TEST_TMP_DIR/worker" <<'EOF'
#!/usr/bin/env bash
printf '%s (Claude Code)\n' "${WORKER_VERSION:-}"
EOF
    chmod +x "$TEST_TMP_DIR/worker"
    export WORKER_VERSION
    mkdir -p "$TEST_TMP_DIR/bedrock-settings" "$TEST_TMP_DIR/linked"
    ln -s "$fake_bin/claude" "$TEST_TMP_DIR/linked/claude"
    ln -s "$fake_bin/claude" "$TEST_TMP_DIR/linked/other"
    printf '%s\n' '{"env":{"CLAUDE_CODE_USE_BEDROCK":' '"1"}}' > "$TEST_TMP_DIR/bedrock-settings/settings.json"
    git init -q "$TEST_TMP_DIR/repo with space"
    mkdir -p "$TEST_TMP_DIR/repo with space/src" "$TEST_TMP_DIR/repo with space/.claude"
    cp "$TEST_TMP_DIR/bedrock-settings/settings.json" "$TEST_TMP_DIR/repo with space/.claude/settings.local.json"
    if [[ "$(PROJECT_ROOT="$TEST_TMP_DIR/repo with space/src" detected_sonnet 2.1.354)" == claude-sonnet-5-5 &&
          "$(WORKER_VERSION=2.1.353 OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/worker" detected_sonnet 2.1.354 "" false)" == claude-sonnet-5-5 &&
          "$(WORKER_VERSION=2.1.354 OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/worker" detected_sonnet 2.1.353 "" false)" == claude-sonnet-5-6 &&
          "$(LAUNCHER_FAILS=1 WORKER_VERSION=2.1.354 OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/worker" detected_sonnet 2.1.354 "" false)" == claude-sonnet-5-6 &&
          "$(LAUNCHER_FAILS=1 WORKER_VERSION=2.1.353 OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/worker" detected_sonnet 2.1.354 "" false)" == claude-sonnet-5-5 &&
          "$(LAUNCHER_FAILS=1 detected_sonnet 2.1.354 "" false)" == claude-sonnet-4.6 &&
          "$(OCTOPUS_CLAUDE_BIN="claude --strict-mcp-config" detected_sonnet 2.1.354)" == claude-sonnet-5-6 &&
          "$(OCTOPUS_CLAUDE_BIN="\"$fake_bin/claude\" --strict-mcp-config" detected_sonnet 2.1.354)" == claude-sonnet-5-6 &&
          "$(OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/linked/claude" detected_sonnet 2.1.354)" == claude-sonnet-5-6 &&
          "$(OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/linked/other" detected_sonnet 2.1.354)" == claude-sonnet-5-5 &&
          "$(WORKER_VERSION=none OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/worker" detected_sonnet 2.1.354 "" false)" == claude-sonnet-5-5 &&
          "$(WORKER_VERSION=2.1.250 OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/worker" detected_sonnet 2.1.354 opus_default_model false)" == claude-opus-5 &&
          "$(CLAUDE_CONFIG_DIR="$TEST_TMP_DIR/bedrock-settings" detected_sonnet 2.1.354)" == claude-sonnet-5-5 &&
          "$(AWS_REGION=us-east-1 AWS_ACCESS_KEY_ID=fixture AWS_BEDROCK_REGION=us-east-1 detected_sonnet 2.1.354)" == claude-sonnet-5-6 &&
          "$(CLAUDE_CODE_USE_BEDROCK=false CLAUDE_CODE_USE_MANTLE=0 detected_sonnet 2.1.354)" == claude-sonnet-5-6 &&
          "$(CLAUDE_CODE_USE_BEDROCK=1 detected_sonnet 2.1.354)" == claude-sonnet-5-5 &&
          "$(OCTOPUS_CLAUDE_BIN="env CLAUDE_CODE_USE_BEDROCK=1 claude" detected_sonnet 2.1.354 "" false)" == claude-sonnet-5-5 &&
          "$(OCTOPUS_CLAUDE_BIN="env CLAUDE_CODE_USE_BEDROCK=0 claude" detected_sonnet 2.1.354 "" false)" == claude-sonnet-5-6 &&
          "$(OCTOPUS_CLAUDE_BIN="claude --settings $TEST_TMP_DIR/bedrock-settings/settings.json" detected_sonnet 2.1.354 "" false)" == claude-sonnet-5-5 &&
          "$(PROJECT_ROOT="$TEST_TMP_DIR" OCTOPUS_CLAUDE_BIN="claude --settings ./bedrock-settings/settings.json" detected_sonnet 2.1.354 "" false)" == claude-sonnet-5-5 &&
          "$(cd "$TEST_TMP_DIR" && mkdir -p app/.claude && cp bedrock-settings/settings.json app/.claude/ && PROJECT_ROOT=app detected_sonnet 2.1.354)" == claude-sonnet-5-5 &&
          "$(OCTOPUS_CLAUDE_BIN="env CLAUDE_CONFIG_DIR=$TEST_TMP_DIR/bedrock-settings claude" detected_sonnet 2.1.354 "" false)" == claude-sonnet-5-5 &&
          "$(OCTOPUS_CLAUDE_BIN="claude --settings='{\"env\":{\"CLAUDE_CODE_USE_MANTLE\":\"1\"}}'" detected_sonnet 2.1.354 "" false)" == claude-sonnet-5-5 &&
          "$(CLAUDE_CODE_USE_MANTLE=1 detected_sonnet 2.1.354 opus_default_model)" == claude-opus-5-5 ]]; then
        test_pass
    else
        test_fail "Claude 5.6 support did not come from the worker that receives the model"
    fi

    test_case "a configured worker counts when no claude is installed"
    no_claude_path=""
    IFS=: read -r -a path_dirs <<< "$PATH"
    for dir in "${path_dirs[@]}"; do
        if [[ -x "$dir/claude" ]]; then # Keep the folder's other tools.
            copy="$(mktemp -d "$TEST_TMP_DIR/no-claude.XXXXXX")"
            ln -s "$dir"/* "$copy/"
            rm "$copy/claude"
            dir="$copy"
        fi
        no_claude_path+="${no_claude_path:+:}$dir"
    done
    if [[ -x /usr/local/bin/claude ]]; then
        test_skip "Claude is installed in /usr/local/bin"
    elif [[ "$(HOME="$TEST_TMP_DIR" PATH="$no_claude_path" WORKER_VERSION=2.1.354 OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/worker" detected_sonnet 2.1.354 "" false)" == claude-sonnet-5-6 ]]; then
        test_pass
    else
        test_fail "the worker's version was ignored without a claude on PATH"
    fi

    test_case "Bedrock in managed settings keeps the 5.5 default"
    managed_ok=true
    for managed_file in managed/managed-settings.json managed/managed-settings.d/10.json \
        managed-mac/managed-settings.json managed-mac/managed-settings.d/10.json; do
        mkdir -p "$TEST_TMP_DIR/${managed_file%/*}"
        cp "$TEST_TMP_DIR/bedrock-settings/settings.json" "$TEST_TMP_DIR/$managed_file"
        [[ "$(detected_sonnet 2.1.354)" == claude-sonnet-5-5 ]] || managed_ok=false
        rm "$TEST_TMP_DIR/$managed_file"
        [[ "$(detected_sonnet 2.1.354)" == claude-sonnet-5-6 ]] || managed_ok=false
    done
    if [[ "$managed_ok" == true ]]; then
        test_pass
    else
        test_fail "a managed Bedrock switch was missed or leaked into other cases"
    fi

    test_case "a Claude command that can change by folder keeps the 5.5 default"
    mkdir -p "$TEST_TMP_DIR/manager/shims" "$TEST_TMP_DIR/manager/.volta/bin" "$TEST_TMP_DIR/manager/direct"
    for dir in shims .volta/bin direct; do
        printf '#!/usr/bin/env bash\necho "2.1.354 (Claude Code)"\n' > "$TEST_TMP_DIR/manager/$dir/claude"
        chmod +x "$TEST_TMP_DIR/manager/$dir/claude"
    done
    mkdir "$TEST_TMP_DIR/manager/linked"
    ln -s ../shims/claude "$TEST_TMP_DIR/manager/linked/claude"
    ln -s shims "$TEST_TMP_DIR/manager/linked-folder"
    chain=shims/claude
    for hop in 1 2 3 4 5 6 7 8; do # The shim is the eighth hop's target.
        mkdir "$TEST_TMP_DIR/manager/hop$hop"
        ln -s "../$chain" "$TEST_TMP_DIR/manager/hop$hop/claude"
        chain="hop$hop/claude"
    done
    mkdir -p "$TEST_TMP_DIR/manager/volta/bin" "$TEST_TMP_DIR/manager/other-volta" "$TEST_TMP_DIR/manager/deep/shims" "$TEST_TMP_DIR/manager/deep/x"
    cp "$TEST_TMP_DIR/manager/direct/claude" "$TEST_TMP_DIR/manager/volta/bin/claude"
    cp "$TEST_TMP_DIR/manager/direct/claude" "$TEST_TMP_DIR/manager/other-volta/volta-shim"
    ln -s volta-shim "$TEST_TMP_DIR/manager/other-volta/claude"
    ln -s volta/bin "$TEST_TMP_DIR/manager/volta-link"
    # Logically up/../bin is manager/bin, but the kernel reads it as manager/deep/bin.
    mkdir "$TEST_TMP_DIR/manager/bin"
    cp "$TEST_TMP_DIR/manager/direct/claude" "$TEST_TMP_DIR/manager/bin/claude"
    cp "$TEST_TMP_DIR/manager/direct/claude" "$TEST_TMP_DIR/manager/deep/shims/claude"
    ln -s deep/x "$TEST_TMP_DIR/manager/up"
    ln -s shims "$TEST_TMP_DIR/manager/deep/bin"
    managed_sonnet() { ( cd "$TEST_TMP_DIR/manager" && PATH="$1:$PATH" detected_sonnet 2.1.354 "" false ); }
    if [[ "$(managed_sonnet "$TEST_TMP_DIR/manager/direct")" == claude-sonnet-5-6 &&
          "$(managed_sonnet "$TEST_TMP_DIR/manager/shims")" == claude-sonnet-5-5 &&
          "$(managed_sonnet "$TEST_TMP_DIR/manager/.volta/bin")" == claude-sonnet-5-5 &&
          "$(PATH="$TEST_TMP_DIR/manager/shims:$PATH" detected_sonnet 2.1.354 "" true)" == claude-sonnet-5-5 &&
          "$(managed_sonnet shims)" == claude-sonnet-5-5 && "$(managed_sonnet direct)" == claude-sonnet-5-5 &&
          "$(managed_sonnet "./node_modules/.bin:$TEST_TMP_DIR/manager/direct")" == claude-sonnet-5-5 &&
          "$(managed_sonnet "$TEST_TMP_DIR/manager/linked")" == claude-sonnet-5-5 &&
          "$(managed_sonnet "$TEST_TMP_DIR/manager/linked-folder")" == claude-sonnet-5-5 &&
          "$(VOLTA_HOME="$TEST_TMP_DIR/manager/volta" managed_sonnet "$TEST_TMP_DIR/manager/volta/bin")" == claude-sonnet-5-5 &&
          "$(VOLTA_HOME="$TEST_TMP_DIR/manager/volta" managed_sonnet "$TEST_TMP_DIR/manager/volta-link")" == claude-sonnet-5-5 &&
          "$(managed_sonnet "$TEST_TMP_DIR/manager/other-volta")" == claude-sonnet-5-5 &&
          "$(managed_sonnet "$TEST_TMP_DIR/manager/up/../bin")" == claude-sonnet-5-5 &&
          "$(managed_sonnet "$TEST_TMP_DIR/manager/hop8")" == claude-sonnet-5-5 &&
          "$(managed_sonnet "~+/bin:$TEST_TMP_DIR/manager/direct")" == claude-sonnet-5-5 &&
          "$(managed_sonnet "$TEST_TMP_DIR/manager/direct/:/usr/bin:/bin:./later")" == claude-sonnet-5-6 &&
          "$(managed_sonnet ":$TEST_TMP_DIR/manager/direct")" == claude-sonnet-5-5 &&
          "$(managed_sonnet "$TEST_TMP_DIR/manager/empty:~/bin:$TEST_TMP_DIR/manager/direct")" == claude-sonnet-5-5 &&
          "$(managed_sonnet "~octo_no_such_user/bin:$TEST_TMP_DIR/manager/direct")" == claude-sonnet-5-5 &&
          "$(OCTOPUS_CLAUDE_BIN="env A=1 claude" managed_sonnet "$TEST_TMP_DIR/manager/empty:~/bin:$TEST_TMP_DIR/manager/direct")" == claude-sonnet-5-5 &&
          "$(OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/manager/direct/claude" managed_sonnet "./node_modules/.bin")" == claude-sonnet-5-6 &&
          "$(OCTOPUS_CLAUDE_BIN=./direct/claude managed_sonnet "$TEST_TMP_DIR/manager/direct")" == claude-sonnet-5-5 &&
          "$(OCTOPUS_CLAUDE_BIN="env PATH=bin:$TEST_TMP_DIR/manager/direct:/usr/bin:/bin claude" managed_sonnet "$TEST_TMP_DIR/manager/direct")" == claude-sonnet-5-5 &&
          "$(OCTOPUS_CLAUDE_BIN="env PATH=bin:/usr/bin:/bin $TEST_TMP_DIR/manager/direct/claude" managed_sonnet "$TEST_TMP_DIR/manager/direct")" == claude-sonnet-5-6 &&
          "$(OCTOPUS_CLAUDE_BIN="env A=1 ./direct/claude" managed_sonnet "$TEST_TMP_DIR/manager/direct")" == claude-sonnet-5-5 &&
          "$(OCTOPUS_CLAUDE_BIN="env A=1 $TEST_TMP_DIR/manager/direct/claude" managed_sonnet "./node_modules/.bin")" == claude-sonnet-5-6 &&
          "$(OCTOPUS_CLAUDE_BIN="env A=1 claude" managed_sonnet "$TEST_TMP_DIR/manager/shims")" == claude-sonnet-5-5 &&
          "$(OCTOPUS_CLAUDE_BIN="$TEST_TMP_DIR/manager/direct/claude" managed_sonnet "$TEST_TMP_DIR/manager/shims")" == claude-sonnet-5-6 &&
          "$(OCTOPUS_OPUS_MODEL=claude-opus-5-6 PATH="$TEST_TMP_DIR/manager/shims:$PATH" detected_sonnet 2.1.354 opus_default_model false)" == claude-opus-5-6 ]]; then
        test_pass
    else
        test_fail "a folder-dependent Claude decided the 5.6 default"
    fi

    test_case "Bedrock settings committed at the repository root count from a subfolder"
    git init -q "$TEST_TMP_DIR/bedrock-repo"
    mkdir -p "$TEST_TMP_DIR/bedrock-repo/.claude" "$TEST_TMP_DIR/bedrock-repo/src"
    cp "$TEST_TMP_DIR/bedrock-settings/settings.json" "$TEST_TMP_DIR/bedrock-repo/.claude/settings.json"
    if [[ "$(cd "$TEST_TMP_DIR/bedrock-repo/src" && PROJECT_ROOT="$PWD" detected_sonnet 2.1.354)" == claude-sonnet-5-5 ]]; then
        test_pass
    else
        test_fail "the committed Bedrock switch was missed"
    fi

    test_case "Bedrock settings in the folder Octopus starts in count with --dir"
    mkdir -p "$TEST_TMP_DIR/bedrock-launcher/.claude" "$TEST_TMP_DIR/other-project"
    cp "$TEST_TMP_DIR/bedrock-settings/settings.json" "$TEST_TMP_DIR/bedrock-launcher/.claude/settings.json"
    if [[ "$(cd "$TEST_TMP_DIR/bedrock-launcher" && PROJECT_ROOT="$TEST_TMP_DIR/other-project" detected_sonnet 2.1.354)" == claude-sonnet-5-5 &&
          "$(cd "$TEST_TMP_DIR" && CLAUDE_CONFIG_DIR=./bedrock-settings PROJECT_ROOT="$TEST_TMP_DIR/other-project" detected_sonnet 2.1.354)" == claude-sonnet-5-5 &&
          "$(cd "$TEST_TMP_DIR/other-project" && CLAUDE_CONFIG_DIR=./bedrock-settings PROJECT_ROOT="$TEST_TMP_DIR" detected_sonnet 2.1.354)" == claude-sonnet-5-5 ]]; then
        test_pass
    else
        test_fail "the launcher's Bedrock switch was missed"
    fi

    test_case "every Fable spelling meets the premium-seat guards, and a changed guard is not cached"
    if ( export OCTOPUS_COST_MODE=premium OCTOPUS_CLAUDE_REASONING=max
         printf '%s\n' '{"version":"3.0","providers":{},"tiers":{"premium":{"claude":"opus"}}}' > "$TEST_TMP_DIR/premium.json"
         export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/premium.json"
         for OCTOPUS_OPUS_MODEL in fable claude-fable-5.1 claude-fable-5.2 us.anthropic.claude-fable-5-2 arn:aws:bedrock:us-east-1:000000000000:inference-profile/us.anthropic.claude-fable-5-2 claude-fable-5-1; do
             export OCTOPUS_OPUS_MODEL
             [[ "$(get_agent_command claude 2>/dev/null)" == *fable*"--effort high"* &&
                "$(get_agent_command claude review security-auditor 2>/dev/null)" == *"--model claude-opus-5 "* &&
                "$(OCTOPUS_FABLE5_FALLBACK_MODEL=fable get_agent_command claude review security-auditor 2>/dev/null)" == *"--model claude-opus-5 "* &&
                "$(OCTOPUS_FABLE5_FALLBACK_MODEL=sonnet OCTOPUS_FABLE5_MAX_INPUT_BYTES=10 get_agent_command claude "" "" 11 2>/dev/null)" == *"--model sonnet "* &&
                "$(OCTOPUS_FABLE5_FALLBACK_MODEL=claude-opus-4.8-fast OCTOPUS_CLAUDE_ALLOWED_MODELS=$OCTOPUS_OPUS_MODEL,claude-opus-4.8-fast,claude-sonnet-5-5 OCTOPUS_FABLE5_MAX_INPUT_BYTES=10 get_agent_command claude "" "" 11 2>/dev/null)" == *"--model claude-opus-4-8-fast "* ]] || exit 1
         done
         get_agent_model claude review security-auditor >/dev/null 2>&1
         [[ "$(OCTOPUS_FABLE5_FALLBACK_MODEL=claude-opus-5-5 get_agent_model claude review security-auditor 2>/dev/null)" == claude-opus-5-5 &&
            "$(OCTOPUS_FABLE5_MODE=off get_agent_model claude review security-auditor 2>/dev/null)" == claude-fable-5-1 ]] ); then
        test_pass
    else
        test_fail "a Fable pin escaped a guard or kept an old route"
    fi

    test_case "an OpenCode pin to a Bedrock Fable model is left alone"
    if [[ "$(OCTOPUS_OPENCODE_MODEL=amazon-bedrock/us.anthropic.claude-fable-5-2 get_agent_model opencode review security-auditor 2>/dev/null)" == amazon-bedrock/us.anthropic.claude-fable-5-2 ]]; then
        test_pass
    else
        test_fail "the Claude reroute changed another provider's model"
    fi

    test_case "Claude allowlists accept aliases and platform IDs, and still refuse Fable"
    platform_id=us.anthropic.claude-opus-5-v1:0
    for seat in claude claude-sonnet claude-opus; do
        [[ "$(OCTOPUS_CLAUDE_ALLOWED_MODELS=$platform_id get_agent_command $seat 2>/dev/null)" == *"--model $platform_id "* ]] || platform_id="rewritten for $seat"
    done
    if [[ "$platform_id" == us.* &&
          "$(OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-opus-4-8-fast,claude-haiku-4.5 get_agent_command claude-sonnet 2>/dev/null)" == *"--model claude-haiku-4-5 "* &&
          "$(OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-opus-4-8 get_agent_command claude-opus 2>/dev/null)" == *"--model claude-opus-4-8 "* &&
          "$(OCTOPUS_CLAUDE_ALLOWED_MODELS=sonnet get_agent_command claude-opus develop implementer 2>/dev/null)" == *"--model sonnet "* &&
          "$(OCTOPUS_CLAUDE_ALLOWED_MODELS=fable,us.anthropic.claude-opus-5-v1:0 validate_model_allowed claude claude-opus-5-6 2>/dev/null)" == us.anthropic.claude-opus-5-v1:0 ]] &&
       ! OCTOPUS_CLAUDE_ALLOWED_MODELS=fable get_agent_command claude-opus develop implementer >/dev/null 2>&1 &&
       ! OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-fable-5-1 get_agent_command claude-opus develop implementer >/dev/null 2>&1; then
        test_pass
    else
        test_fail "a usable Claude allowlist was refused, or Fable was admitted"
    fi

    test_case "a malformed allowlist entry is never dispatched and hides no usable one"
    if ! OCTOPUS_CLAUDE_ALLOWED_MODELS=$'claude-sonnet-5-5\n' get_agent_command claude-sonnet develop synthesizer >/dev/null 2>&1 &&
       ! OCTOPUS_CLAUDE_ALLOWED_MODELS=$'claude-opus-5-5\n' get_agent_command claude-opus develop implementer >/dev/null 2>&1 &&
       ! OPENAI_COMPAT_MODEL=gpt-6.2-sol OPENAI_COMPAT_ALLOWED_MODELS=$'gpt-5.6-terra\n' get_agent_model openai-compatible >/dev/null 2>&1 &&
       [[ "$(OPENAI_COMPAT_MODEL=gpt-6.2-sol OPENAI_COMPAT_ALLOWED_MODELS=gpt-5.6-terra get_agent_model openai-compatible 2>/dev/null)" == gpt-5.6-terra ]] &&
       [[ "$(OCTOPUS_CLAUDE_ALLOWED_MODELS=$'claude-opus-5-5\n,claude-sonnet-5-5' get_agent_command claude-sonnet develop synthesizer 2>/dev/null)" == *"--model claude-sonnet-5-5 "* ]] &&
       [[ "$(OCTOPUS_CLAUDE_ALLOWED_MODELS=$'sonnet\r,claude-haiku-4-5' get_agent_command claude-sonnet develop synthesizer 2>/dev/null)" == *"--model claude-haiku-4-5 "* ]] &&
       [[ "$(OCTOPUS_ANTHROPIC_API_ALLOWED_MODELS=claude-opus-4.8,claude-opus-5-5 validate_model_allowed anthropic-api claude-sonnet-5-5 2>/dev/null)" == claude-opus-5-5 ]] &&
       ! validate_model_name_for_provider opencode -m && validate_model_name_for_provider opencode opencode/gpt-5 &&
       [[ "$(OCTOPUS_CLAUDE_ALLOWED_MODELS=' sonnet,,bad;name,sonnet+,claude-haiku-4-5' get_agent_command claude-opus develop implementer 2>/dev/null)" == *"--model claude-haiku-4-5 "* ]]; then
        test_pass
    else
        test_fail "a malformed allowlist entry was dispatched, or a valid one was refused"
    fi

    test_case "the 5.5 family preference stays on the Claude seats"
    if [[ "$(OCTOPUS_ANTHROPIC_API_ALLOWED_MODELS=claude-sonnet-5-5,claude-opus-5-5 validate_model_allowed anthropic-api claude-opus-5-6 2>/dev/null)" == claude-sonnet-5-5 ]]; then
        test_pass
    else
        test_fail "the Claude seat preference changed another provider"
    fi

    test_case "an allowlist written for Claude 5.5 keeps the same family"
    if [[ "$(OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-sonnet-5-5,claude-opus-5-5 validate_model_allowed claude claude-opus-5-6 2>/dev/null)" == claude-opus-5-5 ]]; then
        test_pass
    else
        test_fail "the 5.6 default fell back to another Claude family"
    fi

    test_case "exact older Sonnet pins and maximum effort stay exact"
    if OCTOPUS_CLAUDE_REASONING=max run_dispatch claude:claude-sonnet-5 &&
        grep -Fxq claude-sonnet-5 "$OCTOPUS_TEST_CAPTURE" &&
        grep -Fxq max "$OCTOPUS_TEST_CAPTURE"; then
        test_pass
    else
        test_fail "an exact model or maximum effort was changed"
    fi

    test_case "premium Opus remains Opus 5.5 at high effort"
    if run_dispatch claude-opus architect &&
        grep -Fxq claude-opus-5-5 "$OCTOPUS_TEST_CAPTURE" &&
        grep -Fxq high "$OCTOPUS_TEST_CAPTURE"; then
        test_pass
    else
        test_fail "premium default was changed by the Sonnet migration"
    fi

    test_summary
}

group_opus_48_routing() {
    set -euo pipefail

    # Behavioral coverage for current-Opus routing (Opus 5 primary, legacy fallback).
    #
    # The companion test-cc-version-detection.sh only checks that the detection
    # blocks and feature flags exist. This file exercises the actual resolution
    # decisions the feature is about:
    #   - opus_default_model() returns the right version for each flag combination
    #   - get_agent_command "claude-opus-fast" preserves the model while using the
    #     supported standard subprocess shape
    #   - get_agent_command "claude-opus" maps phase+complexity to the right effort
    #
    # A regression that, say, made the resolver return 4.7 when 4.8 is supported
    # would pass the detection test but must fail here.

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"

    test_suite "Current Opus Routing (Opus 5)"

    # dispatch.sh calls log() on its sandbox-validation error path; stub it so the
    # functions can run outside orchestrate.sh. _BARE_OPT is empty in normal runs.
    log() { :; }
    export _BARE_OPT=""
    export OCTOPUS_PLATFORM="${OCTOPUS_PLATFORM:-Linux}"
    export PLUGIN_DIR="${PLUGIN_DIR:-$PROJECT_ROOT}"

    # shellcheck disable=SC1091
    source "$PROJECT_ROOT/scripts/lib/model-resolver.sh" 2>/dev/null || true
    # shellcheck disable=SC1091
    source "$PROJECT_ROOT/scripts/lib/agents.sh" 2>/dev/null || true
    # shellcheck disable=SC1091
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh" 2>/dev/null || true

    # Hard fail if the functions under test never loaded — a silent stub would make
    # every assertion meaningless.
    if ! declare -f opus_default_model >/dev/null 2>&1; then
        test_case "opus_default_model() is defined"
        test_fail "opus_default_model not sourced from model-resolver.sh"
        test_summary
        exit 1
    fi
    if ! declare -f get_agent_command >/dev/null 2>&1; then
        test_case "get_agent_command() is defined"
        test_fail "get_agent_command not sourced from dispatch.sh"
        test_summary
        exit 1
    fi

    reset_env() {
        unset OCTOPUS_OPUS_MODEL OCTOPUS_EFFORT_OVERRIDE OCTOPUS_OPUS_MODE OCTOPUS_OPUS5_AUTO_XHIGH
        unset OCTOPUS_CLAUDE_ALLOWED_MODELS
        unset SUPPORTS_OPUS_5_5 SUPPORTS_OPUS_5 SUPPORTS_OPUS_4_8 SUPPORTS_OPUS_4_7
        # orchestrate.sh initializes these to false before detection; mirror that so
        # agents.sh never trips over an unset var (it reads SUPPORTS_SDK_MODEL_CAPS bare).
        export SUPPORTS_EFFORT_COMMAND=false SUPPORTS_EFFORT_CLI_FLAG=false
        export SUPPORTS_XHIGH_EFFORT=false SUPPORTS_SDK_MODEL_CAPS=false
    }

    # ═══════════════════════════════════════════════════════════════════════════════
    # opus_default_model() — version preference + override
    # ═══════════════════════════════════════════════════════════════════════════════

    test_default_prefers_5_5() {
        test_case "opus_default_model → Opus 5.5 when SUPPORTS_OPUS_5_5=true"
        reset_env
        export SUPPORTS_OPUS_5_5=true SUPPORTS_OPUS_5=true SUPPORTS_OPUS_4_8=true
        local got
        got="$(opus_default_model)"
        [[ "$got" == "claude-opus-5-5" ]] && test_pass || test_fail "expected claude-opus-5-5, got $got"
    }

    test_default_falls_back_to_5_without_5_5() {
        test_case "opus_default_model → Opus 5 when Opus 5.5 is unsupported"
        reset_env
        export SUPPORTS_OPUS_5_5=false SUPPORTS_OPUS_5=true SUPPORTS_OPUS_4_8=true
        local got
        got="$(opus_default_model)"
        [[ "$got" == "claude-opus-5" ]] && test_pass || test_fail "expected claude-opus-5, got $got"
    }

    test_default_override_wins_over_5_5() {
        test_case "opus_default_model → OCTOPUS_OPUS_MODEL override wins over Opus 5.5"
        reset_env
        export SUPPORTS_OPUS_5_5=true SUPPORTS_OPUS_5=true OCTOPUS_OPUS_MODEL="claude-opus-5"
        local got
        got="$(opus_default_model)"
        [[ "$got" == "claude-opus-5" ]] && test_pass || test_fail "expected claude-opus-5, got $got"
    }

    detected_opus_default() {
        local version="$1" fake_bin="$TEST_TMP_DIR/fake-claude-$1"
        mkdir -p "$fake_bin"
        printf '#!/usr/bin/env bash\nprintf "%%s (Claude Code)\\n" "%s"\n' "$version" >"$fake_bin/claude"
        chmod +x "$fake_bin/claude"
        (
            reset_env
            SUPPORTS_OPUS_5_5=false SUPPORTS_OPUS_5=false SUPPORTS_OPUS_4_8=false SUPPORTS_OPUS_4_7=false
            OCTOPUS_HOST=claude CLAUDE_CODE_VERSION=""
            PATH="$fake_bin:$PATH" OCTOPUS_CLAUDE_BIN=claude OCTOPUS_SKIP_PROVIDER_PROBES=true \
                detect_claude_code_version >/dev/null 2>&1
            printf '%s|%s|%s\n' "$CLAUDE_CODE_VERSION" "$SUPPORTS_OPUS_5_5" "$(opus_default_model)"
        )
    }

    test_detection_gates_5_5_on_2_1_280() {
        test_case "Claude Code v2.1.280 selects Opus 5.5; v2.1.279 keeps Opus 5"
        local at_floor below_floor
        at_floor="$(detected_opus_default 2.1.280)"
        below_floor="$(detected_opus_default 2.1.279)"
        if [[ "$at_floor" == "2.1.280|true|claude-opus-5-5" && "$below_floor" == "2.1.279|false|claude-opus-5" ]]; then
            test_pass
        else
            test_fail "version gate drifted: at_floor=$at_floor below_floor=$below_floor"
        fi
    }

    test_opus_5_5_catalog_is_automatic() {
        test_case "Opus 5.5 is a canonical catalog entry eligible for automatic routing"
        local ok=true
        is_known_model claude-opus-5-5 || ok=false
        grep -Fxq claude-opus-5-5 < <(octo_model_ids) || ok=false
        [[ "$(get_model_catalog claude-opus-5-5)" == "1000|yes|yes|yes|claude|premium|active" ]] || ok=false
        [[ "$(get_model_policy claude-opus-5-5)" == "automatic|yes|unlimited|unlimited|general" ]] || ok=false
        octo_model_auto_eligible claude-opus-5-5 || ok=false
        octo_model_automatic_target_allowed claude-opus-5-5 claude || ok=false
        octo_model_automatic_target_allowed claude:claude-opus-5-5 || ok=false
        is_known_model claude-opus-5-5-fast && ok=false
        [[ "$ok" == "true" ]] && test_pass || test_fail "claude-opus-5-5 is missing from the catalog or fails closed"
    }

    test_opus_5_5_pricing() {
        test_case "Opus 5.5 pricing comes from the shared table"
        local prices
        prices="$(
            export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
            mkdir -p "$WORKSPACE_DIR"
            source "$PROJECT_ROOT/scripts/lib/cost.sh"
            source "$PROJECT_ROOT/scripts/metrics-tracker.sh"
            printf '%s %s\n' \
                "$(get_model_pricing claude-opus-5-5 claude)" \
                "$(get_model_cost claude-opus-5-5)"
        )"
        [[ "$prices" == "4.00:20.00 4.00" ]] && test_pass || test_fail "unexpected Opus 5.5 pricing: $prices"
    }

    test_opus_5_5_eval_route_uses_host_default() {
        test_case "eval premium Claude routing uses the version-gated Opus default"
        reset_env
        export SUPPORTS_OPUS_5_5=true SUPPORTS_OPUS_5=true
        local got
        got="$(_octo_eval_model_for_class claude premium)"
        [[ "$got" == "claude-opus-5-5" ]] && test_pass || test_fail "expected claude-opus-5-5, got $got"
    }

    test_opus_5_5_config_default_is_selected() {
        test_case "providers.json claude default claude-opus-5-5 is selected, not rejected"
        reset_env
        local config="$TEST_TMP_DIR/providers-opus55.json" trace="$TEST_TMP_DIR/opus55-trace.log" got
        printf '%s\n' '{"version":"3.0","providers":{"claude":{"default":"claude-opus-5-5"}}}' >"$config"
        got="$(
            unset OCTOPUS_CLAUDE_MODEL OCTOPUS_COST_MODE OCTOPUS_ROUTING_POLICY
            TMPDIR="$TEST_TMP_DIR" CLAUDE_CODE_SESSION="opus55-$$" \
                OCTOPUS_PROVIDERS_CONFIG="$config" OCTOPUS_TRACE_MODELS=1 \
                resolve_octopus_model claude claude "" "" 2>"$trace"
        )"
        if [[ "$got" == "claude-opus-5-5" ]] &&
            grep -Fq 'Tier 6 (config default): claude-opus-5-5 ← SELECTED' "$trace" &&
            ! grep -Fq 'REJECTED' "$trace"; then
            test_pass
        else
            test_fail "expected config default claude-opus-5-5, got $got; trace: $(tr '\n' ' ' <"$trace")"
        fi
    }

    test_fast_uses_5_5_when_supported() {
        test_case "claude-opus-fast compatibility → standard claude-opus-5-5 dispatch"
        reset_env
        export SUPPORTS_OPUS_5_5=true SUPPORTS_OPUS_5=true
        local got
        got="$(get_agent_command claude-opus-fast)"
        [[ "$got" == *"--model claude-opus-5-5"* && "$got" != *"--fast"* ]] && test_pass || test_fail "expected standard Opus 5.5 compatibility dispatch, got: $got"
    }

    test_default_prefers_5() {
        test_case "opus_default_model → Opus 5 when SUPPORTS_OPUS_5=true"
        reset_env
        export SUPPORTS_OPUS_5=true SUPPORTS_OPUS_4_8=true SUPPORTS_OPUS_4_7=true
        local got
        got="$(opus_default_model)"
        [[ "$got" == "claude-opus-5" ]] && test_pass || test_fail "expected claude-opus-5, got $got"
    }

    test_default_falls_back_to_48() {
        test_case "opus_default_model → 4.8 when Opus 5 is unsupported"
        reset_env
        export SUPPORTS_OPUS_5=false SUPPORTS_OPUS_4_8=true SUPPORTS_OPUS_4_7=true
        local got
        got="$(opus_default_model)"
        [[ "$got" == "claude-opus-4.8" ]] && test_pass || test_fail "expected claude-opus-4.8, got $got"
    }

    test_default_falls_back_to_47() {
        test_case "opus_default_model → 4.7 when only 4.7 supported"
        reset_env
        export SUPPORTS_OPUS_5=false SUPPORTS_OPUS_4_8=false SUPPORTS_OPUS_4_7=true
        local got
        got="$(opus_default_model)"
        [[ "$got" == "claude-opus-4.7" ]] && test_pass || test_fail "expected claude-opus-4.7, got $got"
    }

    test_default_falls_back_to_46() {
        test_case "opus_default_model → 4.6 when neither 4.8 nor 4.7 supported"
        reset_env
        export SUPPORTS_OPUS_5=false SUPPORTS_OPUS_4_8=false SUPPORTS_OPUS_4_7=false
        local got
        got="$(opus_default_model)"
        [[ "$got" == "claude-opus-4.6" ]] && test_pass || test_fail "expected claude-opus-4.6, got $got"
    }

    test_default_respects_override() {
        test_case "opus_default_model → OCTOPUS_OPUS_MODEL override wins over Opus 5"
        reset_env
        export SUPPORTS_OPUS_5=true SUPPORTS_OPUS_4_8=true OCTOPUS_OPUS_MODEL="claude-opus-4.6"
        local got
        got="$(opus_default_model)"
        [[ "$got" == "claude-opus-4.6" ]] && test_pass || test_fail "expected claude-opus-4.6, got $got"
    }

    # ═══════════════════════════════════════════════════════════════════════════════
    # claude-opus-fast — wire model flag (dot→dash on the CLI)
    # ═══════════════════════════════════════════════════════════════════════════════

    test_fast_uses_5_when_supported() {
        test_case "claude-opus-fast compatibility → standard claude-opus-5 dispatch"
        reset_env
        export SUPPORTS_OPUS_5=true SUPPORTS_OPUS_4_8=true
        local got
        got="$(get_agent_command claude-opus-fast)"
        [[ "$got" == *"--model claude-opus-5"* && "$got" != *"--fast"* ]] && test_pass || test_fail "expected standard Opus 5 compatibility dispatch, got: $got"
    }

    test_fast_falls_back_to_48() {
        test_case "claude-opus-fast compatibility → standard 4.8 when Opus 5 unsupported"
        reset_env
        export SUPPORTS_OPUS_5=false SUPPORTS_OPUS_4_8=true
        local got
        got="$(get_agent_command claude-opus-fast)"
        [[ "$got" == *"--model claude-opus-4-8"* && "$got" != *"--fast"* ]] && test_pass || test_fail "expected standard 4.8 compatibility dispatch, got: $got"
    }

    test_fast_legacy_pin_wins() {
        test_case "claude-opus-fast compatibility preserves explicit 4.6 pin"
        reset_env
        export SUPPORTS_OPUS_5=true SUPPORTS_OPUS_4_8=true OCTOPUS_OPUS_MODEL="claude-opus-4.6"
        local got
        got="$(get_agent_command claude-opus-fast)"
        [[ "$got" == *"--model claude-opus-4-6"* && "$got" != *"--fast"* ]] && test_pass || test_fail "expected standard pinned 4.6 dispatch, got: $got"
    }

    test_fast_model_override_rejects_word_split_injection() {
        test_case "claude-opus-fast rejects a model override that would add CLI arguments"
        reset_env
        export SUPPORTS_OPUS_5=true
        export OCTOPUS_OPUS_MODEL="claude-opus-5 --dangerously-skip-permissions"
        local got=""
        if got="$(get_agent_command claude-opus-fast 2>/dev/null)"; then
            test_fail "unsafe fast-model override was serialized: $got"
        else
            test_pass
        fi
    }

    test_fast_honors_claude_model_allowlist() {
        test_case "claude-opus-fast honors OCTOPUS_CLAUDE_ALLOWED_MODELS"
        reset_env
        export SUPPORTS_OPUS_5=true OCTOPUS_CLAUDE_ALLOWED_MODELS="claude-opus-4.6"
        local got
        got="$(get_agent_command claude-opus-fast)"
        [[ "$got" == *"--model claude-opus-4-6"* && "$got" != *"--fast"* ]] &&
            test_pass || test_fail "expected allowlisted standard 4.6 fallback, got: $got"
    }

    # ═══════════════════════════════════════════════════════════════════════════════
    # claude-opus — phase→effort policy (high default, xhigh for deep work)
    # ═══════════════════════════════════════════════════════════════════════════════

    # Effort mapping needs the SDK model-caps path live.
    enable_effort() {
        export SUPPORTS_SDK_MODEL_CAPS=true SUPPORTS_XHIGH_EFFORT=true
        export SUPPORTS_EFFORT_COMMAND=true SUPPORTS_EFFORT_CLI_FLAG=true
    }

    test_effort_discover_is_high() {
        test_case "claude-opus discover → effort high"
        reset_env
        enable_effort
        local got
        got="$(get_agent_command claude-opus discover)"
        [[ "$got" == *"--effort high"* ]] && test_pass || test_fail "expected high, got: $got"
    }

    test_effort_develop_is_high_on_opus5() {
        test_case "claude-opus develop → effort high by default on Opus 5"
        reset_env
        enable_effort
        export SUPPORTS_OPUS_5=true
        local got
        got="$(get_agent_command claude-opus develop)"
        [[ "$got" == *"--effort high"* ]] && test_pass || test_fail "expected high, got: $got"
    }

    test_effort_deliver_is_high_on_opus5() {
        test_case "claude-opus deliver → effort high by default on Opus 5"
        reset_env
        enable_effort
        export SUPPORTS_OPUS_5=true
        local got
        got="$(get_agent_command claude-opus deliver)"
        [[ "$got" == *"--effort high"* ]] && test_pass || test_fail "expected high, got: $got"
    }

    test_effort_opus5_xhigh_opt_in() {
        test_case "claude-opus develop → xhigh when OCTOPUS_OPUS5_AUTO_XHIGH=1"
        reset_env
        enable_effort
        export SUPPORTS_OPUS_5=true OCTOPUS_OPUS5_AUTO_XHIGH=1
        local got
        got="$(get_agent_command claude-opus develop)"
        [[ "$got" == *"--effort xhigh"* ]] && test_pass || test_fail "expected xhigh opt-in, got: $got"
        unset OCTOPUS_OPUS5_AUTO_XHIGH
    }

    test_effort_define_is_high() {
        test_case "claude-opus define → effort high (ordinary scoping)"
        reset_env
        enable_effort
        local got
        got="$(get_agent_command claude-opus define)"
        [[ "$got" == *"--effort high"* ]] && test_pass || test_fail "expected high, got: $got"
    }

    test_effort_override_respected() {
        test_case "claude-opus develop + OCTOPUS_EFFORT_OVERRIDE=low → low"
        reset_env
        enable_effort
        export OCTOPUS_EFFORT_OVERRIDE=low
        local got
        got="$(get_agent_command claude-opus develop)"
        [[ "$got" == *"--effort low"* ]] && test_pass || test_fail "expected low, got: $got"
    }

    test_effort_omitted_when_unsupported() {
        test_case "claude-opus → no effort flag when host lacks effort support"
        reset_env
        export SUPPORTS_OPUS_5=true
        export SUPPORTS_EFFORT_COMMAND=false SUPPORTS_EFFORT_CLI_FLAG=false SUPPORTS_XHIGH_EFFORT=false
        local got
        got="$(get_agent_command claude-opus develop)"
        if [[ "$got" != *"--effort"* && "$got" == *"--model claude-opus-5"* ]]; then
            test_pass
        else
            test_fail "expected plain '--model opus' with no effort prefix, got: $got"
        fi
    }

    test_model_override_rejects_word_split_injection() {
        test_case "claude-opus rejects a model override that would add CLI arguments"
        reset_env
        export SUPPORTS_OPUS_5=true
        export OCTOPUS_OPUS_MODEL="claude-opus-5 --dangerously-skip-permissions"
        local got=""
        if got="$(get_agent_command claude-opus develop 2>/dev/null)"; then
            test_fail "unsafe model override was serialized: $got"
        else
            test_pass
        fi
    }

    test_opus_honors_claude_model_allowlist() {
        test_case "claude-opus honors OCTOPUS_CLAUDE_ALLOWED_MODELS"
        reset_env
        export SUPPORTS_OPUS_5=true OCTOPUS_CLAUDE_ALLOWED_MODELS="claude-opus-4.6"
        local got
        got="$(get_agent_command claude-opus develop)"
        [[ "$got" == *"--model claude-opus-4-6"* && "$got" != *"--model claude-opus-5"* ]] &&
            test_pass || test_fail "expected allowlisted 4.6 fallback, got: $got"
    }

    test_opus_rejects_unsafe_allowlist_fallback() {
        test_case "claude-opus rejects an unsafe allowlist fallback"
        reset_env
        export SUPPORTS_OPUS_5=true
        export OCTOPUS_CLAUDE_ALLOWED_MODELS="claude-opus-4.6 --dangerously-skip-permissions"
        local got=""
        if got="$(get_agent_command claude-opus develop 2>/dev/null)"; then
            test_fail "unsafe allowlist fallback was serialized: $got"
        else
            test_pass
        fi
    }

    test_effort_override_rejects_word_split_injection() {
        test_case "claude-opus rejects an unsafe effort token before command serialization"
        reset_env
        export SUPPORTS_OPUS_5=true SUPPORTS_EFFORT_COMMAND=true SUPPORTS_EFFORT_CLI_FLAG=true
        export OCTOPUS_EFFORT_OVERRIDE="high EXTRA_ARG"
        # Exercise dispatch.sh's defensive path directly; agents.sh normally rejects
        # this override earlier, but command construction must remain safe on its own.
        unset -f get_effort_level
        local got=""
        if got="$(get_agent_command claude-opus develop 2>/dev/null)"; then
            test_fail "unsafe effort override was serialized: $got"
        else
            test_pass
        fi
    }

    # ═══════════════════════════════════════════════════════════════════════════════
    # RUN
    # ═══════════════════════════════════════════════════════════════════════════════

    test_default_prefers_5_5
    test_default_falls_back_to_5_without_5_5
    test_default_override_wins_over_5_5
    test_detection_gates_5_5_on_2_1_280
    test_opus_5_5_catalog_is_automatic
    test_opus_5_5_pricing
    test_opus_5_5_config_default_is_selected
    test_opus_5_5_eval_route_uses_host_default
    test_default_prefers_5
    test_default_falls_back_to_48
    test_default_falls_back_to_47
    test_default_falls_back_to_46
    test_default_respects_override

    test_fast_uses_5_5_when_supported
    test_fast_uses_5_when_supported
    test_fast_falls_back_to_48
    test_fast_legacy_pin_wins
    test_fast_model_override_rejects_word_split_injection
    test_fast_honors_claude_model_allowlist

    test_effort_discover_is_high
    test_effort_develop_is_high_on_opus5
    test_effort_deliver_is_high_on_opus5
    test_effort_opus5_xhigh_opt_in
    test_effort_define_is_high
    test_effort_override_respected
    test_effort_omitted_when_unsupported
    test_model_override_rejects_word_split_injection
    test_opus_honors_claude_model_allowlist
    test_opus_rejects_unsafe_allowlist_fallback
    # Keep last: this test deliberately removes get_effort_level to cover dispatch's
    # standalone fallback path.
    test_effort_override_rejects_word_split_injection

    test_summary
}

group_claude_opus_command_contract() {
    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Claude Opus command contract"

    export HOME="$TEST_TMP_DIR/home"
    export PLUGIN_DIR="$PROJECT_ROOT"
    export OCTOPUS_PLATFORM=Linux
    export OCTOPUS_DISPATCH_PREVIEW=true
    export _BARE_OPT=""
    mkdir -p "$HOME/.claude-octopus/config"

    log() { :; }
    source "$PROJECT_ROOT/scripts/lib/utils.sh"
    source "$PROJECT_ROOT/scripts/lib/validation.sh"
    source "$PROJECT_ROOT/scripts/lib/model-cache-path.sh"
    source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-routing.sh"
    source "$PROJECT_ROOT/scripts/lib/agents.sh"
    source "$PROJECT_ROOT/scripts/lib/fable5.sh"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"

    reset_command_env() {
        unset OCTOPUS_OPUS_MODEL OCTOPUS_EFFORT_OVERRIDE OCTOPUS_OPUS_MODE
        unset OCTOPUS_REASONING_LEVEL OCTOPUS_REASONING_POLICY
        unset OCTOPUS_FABLE5_FALLBACK_MODEL OCTOPUS_CLAUDE_ALLOWED_MODELS
        export SUPPORTS_OPUS_5=true
        export SUPPORTS_OPUS_4_8=true
        export SUPPORTS_OPUS_4_7=true
        export SUPPORTS_SDK_MODEL_CAPS=true
        export SUPPORTS_EFFORT_COMMAND=true
        export SUPPORTS_EFFORT_CLI_FLAG=true
        export SUPPORTS_XHIGH_EFFORT=false
    }

    token_count() {
        local command="$1" wanted="$2" token count=0
        local -a tokens
        read -ra tokens <<<"$command"
        for token in "${tokens[@]}"; do
            [[ "$token" == "$wanted" ]] && count=$((count + 1))
        done
        printf '%s\n' "$count"
    }

    test_case "standard Opus uses supported effort flag and passes validation"
    reset_command_env
    standard_cmd="$(get_agent_command claude-opus discover reviewer 128)"
    if [[ "$standard_cmd" == "claude --print --model claude-opus-5 --effort high "* ]] &&
        [[ "$standard_cmd" != env\ * ]] &&
        [[ "$standard_cmd" != *" --fast"* ]] &&
        validate_agent_command "$standard_cmd"; then
        test_pass
    else
        test_fail "unsupported or rejected standard command: $standard_cmd"
    fi

    test_case "explicit Fable pin discards legacy fast modifier"
    reset_command_env
    export OCTOPUS_OPUS_MODEL=claude-fable-5
    fable_cmd="$(get_agent_command claude-opus-fast ink architect 128)"
    if [[ "$fable_cmd" == *"--model claude-fable-5"* ]] &&
        [[ "$fable_cmd" == *"--effort high"* ]] &&
        [[ "$fable_cmd" != *"--fast"* ]] &&
        validate_agent_command "$fable_cmd"; then
        test_pass
    else
        test_fail "explicit Fable pin did not use validated standard dispatch: $fable_cmd"
    fi

    test_case "security role reroutes a legacy-fast Fable pin without --fast"
    reset_command_env
    export OCTOPUS_OPUS_MODEL=claude-fable-5
    security_cmd="$(get_agent_command claude-opus-fast ink security-auditor 128)"
    if [[ "$security_cmd" == *"--model claude-opus-5"* ]] &&
        [[ "$security_cmd" != *"--model claude-fable-5"* ]] &&
        [[ "$security_cmd" != *"--fast"* ]] &&
        validate_agent_command "$security_cmd"; then
        test_pass
    else
        test_fail "security reroute did not preserve the standard command contract: $security_cmd"
    fi

    test_case "serialized Claude command has one executable model and print flag"
    reset_command_env
    shape_cmd="$(get_agent_command claude-opus develop implementer 128)"
    if [[ "${shape_cmd%% *}" == "claude" ]] &&
        [[ "$(token_count "$shape_cmd" claude)" -eq 1 ]] &&
        [[ "$(token_count "$shape_cmd" --model)" -eq 1 ]] &&
        [[ "$(token_count "$shape_cmd" --print)" -eq 1 ]] &&
        [[ "$(token_count "$shape_cmd" --effort)" -eq 1 ]] &&
        [[ "$(token_count "$shape_cmd" --fast)" -eq 0 ]] &&
        validate_agent_command "$shape_cmd"; then
        test_pass
    else
        test_fail "Claude argv shape is ambiguous: $shape_cmd"
    fi

    test_case "version-only effort support does not emit an unproven CLI flag"
    reset_command_env
    export SUPPORTS_EFFORT_CLI_FLAG=false
    version_only_cmd="$(get_agent_command claude-opus discover reviewer 128)"
    if [[ "$version_only_cmd" != *"--effort"* ]] && validate_agent_command "$version_only_cmd"; then
        test_pass
    else
        test_fail "version-only support emitted an unproven effort argv flag: $version_only_cmd"
    fi

    test_case "base Claude and Sonnet omit effort when CLI help lacks the flag"
    reset_command_env
    export OCTOPUS_REASONING_LEVEL=high SUPPORTS_EFFORT_CLI_FLAG=false
    claude_cmd="$(get_agent_command claude develop implementer 128)"
    sonnet_cmd="$(get_agent_command claude-sonnet develop implementer 128)"
    if [[ "$claude_cmd" != *"--effort"* ]] &&
        [[ "$sonnet_cmd" != *"--effort"* ]] &&
        validate_agent_command "$claude_cmd" &&
        validate_agent_command "$sonnet_cmd"; then
        test_pass
    else
        test_fail "unsupported effort flag leaked into Claude command: $claude_cmd / $sonnet_cmd"
    fi

    test_case "base Claude and Sonnet retain effort on a capability-proven CLI"
    reset_command_env
    export OCTOPUS_REASONING_LEVEL=medium
    claude_cmd="$(get_agent_command claude develop implementer 128)"
    sonnet_cmd="$(get_agent_command claude-sonnet develop implementer 128)"
    if [[ "$claude_cmd" == *"--effort medium"* ]] &&
        [[ "$sonnet_cmd" == *"--effort medium"* ]]; then
        test_pass
    else
        test_fail "capability-proven effort was dropped: $claude_cmd / $sonnet_cmd"
    fi

    test_case "public Fast Opus guidance matches standard subprocess dispatch"
    claude_guidance="$(tr '\n' ' ' <"$PROJECT_ROOT/CLAUDE.md")"
    if ! grep -q 'Set `OCTOPUS_OPUS_MODE=fast` to force fast mode' "$PROJECT_ROOT/CLAUDE.md" &&
        grep -qi 'legacy.*standard.*dispatch' <<<"$claude_guidance" &&
        grep -qi 'legacy.*standard.*dispatch' "$PROJECT_ROOT/commands/develop.md"; then
        test_pass
    else
        test_fail "public guidance still claims OCTOPUS_OPUS_MODE can force a fast subprocess"
    fi

    test_case "xhigh clamps when the configured CLI lacks xhigh support"
    reset_command_env
    export OCTOPUS_EFFORT_OVERRIDE=xhigh SUPPORTS_XHIGH_EFFORT=false
    xhigh_cmd="$(get_agent_command claude-opus develop reviewer 128)"
    if [[ "$xhigh_cmd" == *"--effort high"* ]] && [[ "$xhigh_cmd" != *"--effort xhigh"* ]]; then
        test_pass
    else
        test_fail "unsupported xhigh was not clamped: $xhigh_cmd"
    fi

    test_case "stub Claude receives only the validated argv contract"
    reset_command_env
    stub_bin="$TEST_TMP_DIR/claude-bin"
    capture="$TEST_TMP_DIR/claude-argv"
    mkdir -p "$stub_bin"
    printf '%s\n' \
        '#!/usr/bin/env bash' \
        ': > "$CLAUDE_ARGV_CAPTURE"' \
        'for arg in "$@"; do printf "%s\\n" "$arg" >> "$CLAUDE_ARGV_CAPTURE"; done' \
        'printf "%s\\n" "contract fixture result"' >"$stub_bin/claude"
    chmod +x "$stub_bin/claude"
    export CLAUDE_ARGV_CAPTURE="$capture"
    stub_cmd="$(get_agent_command claude-opus discover reviewer 128)"
    if validate_agent_command "$stub_cmd"; then
        read -ra stub_argv <<<"$stub_cmd"
        PATH="$stub_bin:$PATH" "${stub_argv[@]}" >/dev/null
    fi
    if [[ -f "$capture" ]] &&
        [[ "$(grep -cx -- '--print' "$capture")" -eq 1 ]] &&
        [[ "$(grep -cx -- '--model' "$capture")" -eq 1 ]] &&
        [[ "$(grep -cx -- '--effort' "$capture")" -eq 1 ]] &&
        ! grep -qx -- '--fast' "$capture"; then
        test_pass
    else
        test_fail "validated command did not reach the Claude stub with the expected argv: $stub_cmd"
    fi

    test_summary
}

group_native_claude_model_cache() {
    # Native Claude model overrides must not depend on shared cache history.
    set -euo pipefail
    PLUGIN_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Native Claude model cache precedence"
    fixture="$(mktemp -d "${TMPDIR:-/tmp}/octopus-native-model.XXXXXX")"
    trap 'rm -rf "$fixture"; cleanup_test_environment' EXIT
    mkdir -p "$fixture/home" "$fixture/cache"
    config="$fixture/providers.json"
    cat >"$config" <<'JSON'
{
  "providers": {
    "claude": {"default": "claude-sonnet-5"},
    "codex": {"default": "gpt-5.6-sol"}
  },
  "routing": {"roles": {"verifier": {"provider": "claude", "model": "claude-opus-5"}}}
}
JSON
    cache="$fixture/cache/octo-model-cache-test-native-model.json"

    # Each call is a new shell, sharing only the owned persistent session cache.
    resolve_child() {
        env -u OCTOPUS_COST_MODE -u OCTOPUS_TASK_CLASS -u OCTOPUS_MODEL_READ_ONLY \
            HOME="$fixture/home" USER=test CLAUDE_CODE_SESSION=native-model \
            TMPDIR="$fixture/cache" OCTOPUS_PROVIDERS_CONFIG="$config" \
            CLAUDE_PLUGIN_ROOT="$PLUGIN_DIR" OCTOPUS_ROUTING_POLICY=off \
            OCTOPUS_FABLE5_MODE=on OCTOPUS_FABLE5_FALLBACK_MODEL="${5:-claude-opus-5}" \
            CLAUDE_MODEL="${1:-}" OCTOPUS_CLAUDE_MODEL="${2:-}" OCTOPUS_CODEX_MODEL= \
            bash -c 'log() { :; }; source "$1/scripts/lib/model-resolver.sh";
                 resolve_octopus_model "$2" "$2" probe "$3"' \
            _ "$PLUGIN_DIR" "${3:-claude}" "${4:-}"
    }
    check_model() {
        test_case "$3"
        if [[ "$1" == "$2" ]]; then test_pass; else test_fail "expected [$2], got [$1]"; fi
    }

    check_model "$(resolve_child)" claude-sonnet-5 "fresh default populates the shared session cache"
    cp "$cache" "$fixture/default-cache.json"
    check_model "$(resolve_child claude-haiku-4-5-20251001)" claude-haiku-4-5-20251001 \
        "native override beats a default cached by another process"
    test_case "native override leaves prior shared cache bytes unchanged"
    if cmp -s "$fixture/default-cache.json" "$cache"; then test_pass; else test_fail "native override modified shared cache"; fi
    check_model "$(resolve_child)" claude-sonnet-5 "removing native override retains the cached default"
    check_model "$(resolve_child claude-haiku-4-5-20251001 claude-opus-5)" claude-opus-5 \
        "explicit Octopus provider pin beats native override and cached default"

    rm -f "$cache"
    check_model "$(resolve_child claude-haiku-4-5-20251001)" claude-haiku-4-5-20251001 \
        "native override resolves with an empty cache"
    test_case "native override does not create a shared cache entry"
    if [[ ! -e "$cache" ]]; then test_pass; else test_fail "native override created a cache entry"; fi
    check_model "$(resolve_child)" claude-sonnet-5 "native override removal returns to the configured default"
    check_model "$(resolve_child '' '' claude verifier)" claude-opus-5 "role route populates its own cache entry"
    check_model "$(resolve_child claude-haiku-4-5-20251001 '' claude verifier)" claude-haiku-4-5-20251001 \
        "native override intentionally outranks a warm explicit role route"
    check_model "$(resolve_child '' '' claude verifier)" claude-opus-5 "unsetting native override restores the role route"
    check_model "$(resolve_child '' '' codex)" gpt-5.6-sol "non-Claude default populates its cache"
    check_model "$(resolve_child claude-haiku-4-5-20251001 '' codex)" gpt-5.6-sol \
        "native Claude override leaves other providers unchanged"

    test_case "native override bypasses process-local memory cache too"
    if env -u OCTOPUS_TASK_CLASS -u OCTOPUS_MODEL_READ_ONLY HOME="$fixture/home" TMPDIR="$fixture/cache" USER=test CLAUDE_CODE_SESSION=native-model \
        OCTOPUS_PROVIDERS_CONFIG="$config" CLAUDE_PLUGIN_ROOT="$PLUGIN_DIR" \
        CLAUDE_MODEL= OCTOPUS_CLAUDE_MODEL= OCTOPUS_COST_MODE=standard OCTOPUS_ROUTING_POLICY=off \
        bash -c 'log() { :; }; source "$1/scripts/lib/model-resolver.sh";
             resolve_octopus_model claude claude memory > "$2" || exit 1;
             [[ "$(< "$2")" == claude-sonnet-5 ]] || exit 1;
             export CLAUDE_MODEL=claude-haiku-4-5-20251001;
             [[ "$(resolve_octopus_model claude claude memory)" == "$CLAUDE_MODEL" ]]' \
        _ "$PLUGIN_DIR" "$fixture/memory-default"; then
        test_pass
    else
        test_fail "memory cache hid the native override"
    fi

    test_case "invalid native override is rejected even with a valid warm cache"
    if resolve_child 'bad model' >"$fixture/invalid.out" 2>"$fixture/invalid.err"; then
        test_fail "warm cache masked an invalid native override"
    elif [[ ! -s "$fixture/invalid.out" ]]; then
        test_pass
    else
        test_fail "invalid native override produced a model"
    fi

    rm -f "$cache"
    test_case "invalid native override is rejected with an empty cache too"
    if resolve_child 'bad model' >"$fixture/invalid-empty.out" 2>"$fixture/invalid-empty.err"; then
        test_fail "empty cache admitted an invalid native override"
    elif [[ ! -s "$fixture/invalid-empty.out" && ! -e "$cache" ]]; then
        test_pass
    else
        test_fail "invalid native override produced output or cached state"
    fi
    check_model "$(resolve_child claude-fable-5-1 '' claude security-reviewer)" claude-opus-5 \
        "native model pin retains the existing Fable security reroute"

    for cache_state in cold warm; do
        rm -f "$cache"
        if [[ "$cache_state" == warm ]]; then
            resolve_child '' '' claude security-reviewer >"$fixture/warm-security.out"
        fi
        test_case "invalid native Fable fallback is rejected with a $cache_state cache"
        if resolve_child claude-fable-5-1 '' claude security-reviewer 'bad model' \
            >"$fixture/bad-fallback-$cache_state.out" 2>"$fixture/bad-fallback-$cache_state.err"; then
            test_fail "invalid effective fallback was admitted"
        elif [[ ! -s "$fixture/bad-fallback-$cache_state.out" ]]; then
            test_pass
        else
            test_fail "invalid effective fallback reached model output"
        fi
        check_model "$(resolve_child claude-fable-5-1 '' claude security-reviewer)" claude-opus-5 \
            "valid native Fable fallback still resolves with a $cache_state cache"
        check_model "$(resolve_child '' '' claude security-reviewer)" claude-sonnet-5 \
            "removing a native Fable pin restores the configured model after $cache_state resolution"
    done

    test_case "explicit provider pins also reject an invalid effective Fable fallback"
    if resolve_child '' claude-fable-5-1 claude security-reviewer 'bad model' \
        >"$fixture/bad-explicit-fallback.out" 2>"$fixture/bad-explicit-fallback.err"; then
        test_fail "explicit pin emitted an invalid effective fallback"
    elif [[ ! -s "$fixture/bad-explicit-fallback.out" ]]; then
        test_pass
    else
        test_fail "invalid explicit fallback reached model output"
    fi

    test_case "failed model reroute preserves its status and does not emit partial output"
    if env HOME="$fixture/home" TMPDIR="$fixture/cache" USER=test CLAUDE_CODE_SESSION=native-model \
        OCTOPUS_PROVIDERS_CONFIG="$config" CLAUDE_PLUGIN_ROOT="$PLUGIN_DIR" \
        CLAUDE_MODEL=claude-fable-5-1 OCTOPUS_CLAUDE_MODEL= OCTOPUS_COST_MODE=standard OCTOPUS_ROUTING_POLICY=off \
        bash -c 'log() { :; }; source "$1/scripts/lib/model-resolver.sh";
             fable5_maybe_reroute() { printf "partial-model\n"; return 47; };
             status=0;
             resolve_octopus_model claude claude probe security-reviewer > "$2" || status=$?;
             [[ "$status" -eq 47 && ! -s "$2" ]]' \
        _ "$PLUGIN_DIR" "$fixture/failed-reroute.out"; then
        test_pass
    else
        test_fail "reroute failure was masked or emitted a model"
    fi

    test_summary
}

run_provider_suite "$@" -- \
    group_sonnet_55_routing \
    group_opus_48_routing \
    group_claude_opus_command_contract \
    group_native_claude_model_cache
