#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=tests/unit/test-provider-registry.sh
source "$SCRIPT_DIR/test-provider-registry.sh"

group_fable5_mode() {
    # Tests for Fable 5 mode detection and dispatch guards (lib/fable5.sh, v9.51).
    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "fable5 mode"

    TMP_DIR="$(mktemp -d)"
    trap 'rm -rf "$TMP_DIR"' EXIT

    # Quiet logger for sourced libs
    log() { :; }

    source "$PROJECT_ROOT/scripts/lib/fable5.sh"

    # ── Detection ──────────────────────────────────────────────────────────────

    test_case "inactive with no pins (auto)"
    if ! env "OCTOPUS_FABLE5_MODE=auto" "OCTOPUS_OPUS_MODEL=" "OCTOPUS_CLAUDE_SDK_MODEL=" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_mode_active' _ "$PROJECT_ROOT"; then
        test_pass
    else
        test_fail "mode active without any pin"
    fi

    test_case "active with OCTOPUS_OPUS_MODEL pin"
    if env "OCTOPUS_OPUS_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_mode_active' _ "$PROJECT_ROOT"; then
        test_pass
    else
        test_fail "opus pin not detected"
    fi

    test_case "active with OCTOPUS_CLAUDE_SDK_MODEL pin"
    if env "OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_mode_active' _ "$PROJECT_ROOT"; then
        test_pass
    else
        test_fail "sdk pin not detected"
    fi

    test_case "active with a Fable 5.1 opus pin"
    if env "OCTOPUS_OPUS_MODEL=claude-fable-5-1" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_mode_active' _ "$PROJECT_ROOT"; then
        test_pass
    else
        test_fail "Fable 5.1 opus pin not detected"
    fi

    test_case "Fable 5.2 pins activate runtime and SessionStart guidance"
    if OCTOPUS_OPUS_MODEL=claude-fable-5-2 fable5_mode_active &&
        OCTOPUS_OPUS_MODEL=claude-fable-5-2 bash "$PROJECT_ROOT/hooks/fable5-inject.sh" | grep -q 'FABLE 5 MODE ACTIVE'; then
        test_pass
    else
        test_fail "Fable 5.2 did not activate guards and host guidance"
    fi

    test_case "OCTOPUS_FABLE5_MODE=off disables despite pin"
    if ! env "OCTOPUS_FABLE5_MODE=off" "OCTOPUS_OPUS_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_mode_active' _ "$PROJECT_ROOT"; then
        test_pass
    else
        test_fail "off did not disable"
    fi

    test_case "OCTOPUS_FABLE5_MODE=on forces active without pins"
    if env "OCTOPUS_FABLE5_MODE=on" "OCTOPUS_OPUS_MODEL=" "OCTOPUS_CLAUDE_SDK_MODEL=" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_mode_active' _ "$PROJECT_ROOT"; then
        test_pass
    else
        test_fail "on did not force active"
    fi

    # ── Effort clamp ───────────────────────────────────────────────────────────

    test_case "clamps xhigh to high with opus pin"
    out=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_clamp_effort xhigh' _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "high" ]]; then
        test_pass
    else
        test_fail "expected high, got '$out'"
    fi

    test_case "leaves high untouched with opus pin"
    out=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_clamp_effort high' _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "high" ]]; then
        test_pass
    else
        test_fail "expected high, got '$out'"
    fi

    test_case "does not clamp without opus pin (sdk pin alone)"
    out=$(env "OCTOPUS_OPUS_MODEL=" "OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_clamp_effort xhigh' _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "xhigh" ]]; then
        test_pass
    else
        test_fail "expected xhigh (sdk shim takes no effort flag), got '$out'"
    fi

    test_case "does not clamp when mode off"
    out=$(env "OCTOPUS_FABLE5_MODE=off" "OCTOPUS_OPUS_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_clamp_effort xhigh' _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "xhigh" ]]; then
        test_pass
    else
        test_fail "expected xhigh with mode off, got '$out'"
    fi

    test_case "get_effort_level override path clamps under pin"
    out=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5" "OCTOPUS_EFFORT_OVERRIDE=xhigh" \
        "SUPPORTS_SDK_MODEL_CAPS=true" bash -c \
        'log(){ :; }; source "$1/scripts/lib/fable5.sh"; source "$1/scripts/lib/agents.sh" 2>/dev/null || true; get_effort_level tangle 3' \
        _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "high" ]]; then
        test_pass
    else
        test_fail "expected high from get_effort_level, got '$out'"
    fi

    # ── Security reroute ───────────────────────────────────────────────────────

    test_case "reroutes security role off Fable 5"
    out=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_maybe_reroute claude-fable-5 security-auditor claude-opus ink' \
        _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "expected claude-opus-5, got '$out'"
    fi

    test_case "reroutes security role off Fable 5.1"
    out=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5-1" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_maybe_reroute claude-fable-5-1 security-auditor claude-opus ink' \
        _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "expected claude-opus-5, got '$out'"
    fi

    test_case "security reroute logs the triggering legacy model"
    logged=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5" \
        bash -c 'log(){ printf "%s\n" "$2" >&2; }; source "$1/scripts/lib/fable5.sh"; fable5_maybe_reroute claude-fable-5 security-auditor claude-opus ink >/dev/null' \
        _ "$PROJECT_ROOT" 2>&1)
    if [[ "$logged" == *"claude-fable-5 → claude-opus-5"* &&
        "$logged" != *"claude-fable-5-1 →"* ]]; then
        test_pass
    else
        test_fail "security reroute logged the wrong source model: $logged"
    fi

    test_case "reroutes squeeze phase off Fable 5"
    out=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_maybe_reroute claude-fable-5 "" claude-opus squeeze' \
        _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "expected claude-opus-5, got '$out'"
    fi

    test_case "explicit Fable fallback override wins"
    out=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5" "OCTOPUS_FABLE5_FALLBACK_MODEL=claude-opus-4.8" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_maybe_reroute claude-fable-5 security-auditor claude-opus ink' \
        _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "claude-opus-4.8" ]]; then
        test_pass
    else
        test_fail "expected explicit claude-opus-4.8 fallback, got '$out'"
    fi

    test_case "Fable fallback override cannot target Fable 5"
    out=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5" "OCTOPUS_FABLE5_FALLBACK_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_maybe_reroute claude-fable-5 security-auditor claude-opus ink' \
        _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "unsafe fallback override kept Fable 5: '$out'"
    fi

    test_case "Fable fallback override cannot target Fable 5.1"
    out=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5-1" "OCTOPUS_FABLE5_FALLBACK_MODEL=claude-fable-5-1" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_maybe_reroute claude-fable-5-1 security-auditor claude-opus ink' \
        _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "unsafe fallback override kept Fable 5.1: '$out'"
    fi

    test_case "non-security dispatch keeps Fable 5"
    out=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_maybe_reroute claude-fable-5 architect claude-opus tangle' \
        _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "claude-fable-5" ]]; then
        test_pass
    else
        test_fail "expected claude-fable-5, got '$out'"
    fi

    test_case "non-Fable model passes through security dispatch untouched"
    out=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_maybe_reroute claude-opus-4.8 security-auditor claude-opus ink' \
        _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "claude-opus-4.8" ]]; then
        test_pass
    else
        test_fail "expected pass-through, got '$out'"
    fi

    test_case "mode off keeps Fable 5 on security dispatch"
    out=$(env "OCTOPUS_FABLE5_MODE=off" "OCTOPUS_OPUS_MODEL=claude-fable-5" \
        bash -c 'log(){ :; }; source "$1/scripts/lib/fable5.sh"; fable5_maybe_reroute claude-fable-5 security-auditor claude-opus ink' \
        _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "claude-fable-5" ]]; then
        test_pass
    else
        test_fail "expected claude-fable-5 with mode off, got '$out'"
    fi

    # ── Resolver integration ───────────────────────────────────────────────────

    test_case "resolve_octopus_model reroutes security role under opus pin"
    out=$(cd "$TMP_DIR" && env "TMPDIR=$TMP_DIR" "CLAUDE_CODE_SESSION=fable5-test-$$" \
        "OCTOPUS_OPUS_MODEL=claude-fable-5" "HOME=$TMP_DIR" bash -c '
    log(){ :; }
    source "$1/scripts/lib/fable5.sh"
    source "$1/scripts/lib/model-resolver.sh"
    resolve_octopus_model claude claude-opus ink security-auditor' _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "expected claude-opus-5 from resolver, got '$out'"
    fi

    test_case "resolve_octopus_model keeps Fable 5 for non-security role"
    out=$(cd "$TMP_DIR" && env "TMPDIR=$TMP_DIR" "CLAUDE_CODE_SESSION=fable5-test2-$$" \
        "OCTOPUS_OPUS_MODEL=claude-fable-5" "HOME=$TMP_DIR" bash -c '
    log(){ :; }
    source "$1/scripts/lib/fable5.sh"
    source "$1/scripts/lib/model-resolver.sh"
    resolve_octopus_model claude claude-opus tangle architect' _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == "claude-fable-5" ]]; then
        test_pass
    else
        test_fail "expected claude-fable-5 from resolver, got '$out'"
    fi

    # ── Dispatch wiring ────────────────────────────────────────────────────────

    test_case "dispatch honors Fable 5 pin in claude-opus model flag"
    out=$(env "OCTOPUS_OPUS_MODEL=claude-fable-5" "SUPPORTS_SDK_MODEL_CAPS=false" \
        "SUPPORTS_EFFORT_COMMAND=false" "SUPPORTS_XHIGH_EFFORT=false" \
        "PLUGIN_DIR=$PROJECT_ROOT" bash -c '
    log(){ :; }
    export "_BARE_OPT=" "OCTOPUS_PLATFORM=Linux"
    source "$1/scripts/lib/model-resolver.sh"
    source "$1/scripts/lib/agents.sh"
    source "$1/scripts/lib/dispatch.sh"
    get_agent_command claude-opus tangle architect' _ "$PROJECT_ROOT" 2>/dev/null)
    if [[ "$out" == *"--model claude-fable-5"* ]]; then
        test_pass
    else
        test_fail "dispatch did not honor Fable 5 pin: '$out'"
    fi

    # ── Shim refusal retry ─────────────────────────────────────────────────────

    test_case "shim retries empty Fable 5 output on claude-opus-5"
    STUB_DIR="$TMP_DIR/bin"
    mkdir -p "$STUB_DIR"
    CALL_LOG="$TMP_DIR/calls.log"
    cat >"$STUB_DIR/claude" <<STUB
#!/usr/bin/env bash
echo "\$@" >> "$CALL_LOG"
if [[ "\$*" == *claude-fable-5* ]]; then
    exit 0   # empty output → triggers retry
fi
echo "opus fallback answer"
STUB
    chmod 755 "$STUB_DIR/claude"
    out=$(printf 'test prompt' | env "PATH=$STUB_DIR:/usr/bin:/bin" \
        CLAUDE_SDK_API_KEY=test-key OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5 \
        bash "$PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh" 2>/dev/null)
    if [[ "$out" == "opus fallback answer" ]] && grep -q -- "claude-opus-5" "$CALL_LOG"; then
        test_pass
    else
        test_fail "retry did not reach claude-opus-5: out='$out' calls='$(cat "$CALL_LOG" 2>/dev/null)'"
    fi

    test_case "shim rejects a Fable 5 retry target"
    : >"$CALL_LOG"
    out=$(printf 'test prompt' | env PATH="$STUB_DIR:/usr/bin:/bin" \
        CLAUDE_SDK_API_KEY=test-key OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5 \
        OCTOPUS_FABLE5_FALLBACK_MODEL=claude-fable-5 \
        bash "$PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh" 2>/dev/null)
    if [[ "$out" == "opus fallback answer" ]] &&
        [[ "$(grep -c -- 'claude-fable-5' "$CALL_LOG")" == "1" ]] &&
        grep -q -- "claude-opus-5" "$CALL_LOG"; then
        test_pass
    else
        test_fail "shim retried on Fable 5: out='$out' calls='$(cat "$CALL_LOG" 2>/dev/null)'"
    fi

    test_case "shim does not retry on a model outside its allowlist"
    : >"$CALL_LOG"
    printf 'test prompt' | env PATH="$STUB_DIR:/usr/bin:/bin" \
        CLAUDE_SDK_API_KEY=test-key OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5 \
        OCTOPUS_CLAUDE_SDK_ALLOWED_MODELS=claude-fable-5,claude-sonnet-5-5 \
        bash "$PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh" >/dev/null 2>&1 || true
    if [[ "$(grep -c '' "$CALL_LOG")" == 1 ]] && ! grep -q -- "claude-opus-5" "$CALL_LOG"; then
        test_pass
    else
        test_fail "shim retried outside the allowlist: $(cat "$CALL_LOG")"
    fi

    test_case "shim retries when the allowlist spells the fallback differently"
    : >"$CALL_LOG"
    printf 'test prompt' | env PATH="$STUB_DIR:/usr/bin:/bin" \
        CLAUDE_SDK_API_KEY=test-key OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5-1 \
        OCTOPUS_FABLE5_FALLBACK_MODEL=claude-opus-4-8 \
        OCTOPUS_CLAUDE_SDK_ALLOWED_MODELS=claude-fable-5-1,claude-opus-4.8 \
        bash "$PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh" >/dev/null 2>&1 || true
    if [[ "$(grep -c '' "$CALL_LOG")" == 2 ]] && grep -q -- "claude-opus-4-8" "$CALL_LOG"; then
        test_pass
    else
        test_fail "an allowlisted fallback was skipped: $(cat "$CALL_LOG")"
    fi

    test_case "the security reroute leaves another provider's aliases alone"
    source "$PROJECT_ROOT/scripts/lib/fable5.sh"
    if [[ "$(fable5_maybe_reroute fable security-auditor openai-compatible review)" == fable &&
          "$(fable5_maybe_reroute claude-fable-5.1 security-auditor openai-compatible review)" == claude-fable-5.1 &&
          "$(fable5_maybe_reroute claude-fable-5-1 security-auditor openai-compatible review 2>/dev/null)" == claude-opus-5 &&
          "$(fable5_maybe_reroute fable security-auditor claude-opus review 2>/dev/null)" == claude-opus-5 ]]; then
        test_pass
    else
        test_fail "the reroute changed a gateway alias or missed a Claude seat"
    fi

    test_case "shim and dispatch agree on which models are Fable"
    eval "$(sed -n '/^_is_fable() {/,/^}/p' "$PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh")"
    local id disagree=""
    for id in fable claude-fable-5 claude-fable-5.1 claude-fable-5-2 us.anthropic.claude-fable-5-2 claude-fable-50 \
        arn:aws:bedrock:us-east-1:000000000000:inference-profile/us.anthropic.claude-fable-5-2 \
        vendor/x.claude-fable-5 openrouter/anthropic/claude-fable-5-1 claude-opus-5 ""; do
        [[ "$(_is_fable "$id"; echo $?)" == "$(fable5_is_model "$id"; echo $?)" ]] || disagree+=" $id"
    done
    if [[ -z "$disagree" ]]; then
        test_pass
    else
        test_fail "the helper would retry differently from dispatch for:$disagree"
    fi

    test_case "shim does not retry when Fable 5 output is non-empty"
    : >"$CALL_LOG"
    cat >"$STUB_DIR/claude" <<STUB
#!/usr/bin/env bash
echo "\$@" >> "$CALL_LOG"
echo "fable answer"
STUB
    chmod 755 "$STUB_DIR/claude"
    out=$(printf 'test prompt' | env PATH="$STUB_DIR:/usr/bin:/bin" \
        CLAUDE_SDK_API_KEY=test-key OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5 \
        bash "$PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh" 2>/dev/null)
    if [[ "$out" == "fable answer" && "$(grep -c '' "$CALL_LOG")" == "1" ]]; then
        test_pass
    else
        test_fail "unexpected retry: out='$out' calls='$(cat "$CALL_LOG" 2>/dev/null)'"
    fi

    test_case "shim skips retry with OCTOPUS_FABLE5_NO_RETRY=1"
    : >"$CALL_LOG"
    cat >"$STUB_DIR/claude" <<STUB
#!/usr/bin/env bash
echo "\$@" >> "$CALL_LOG"
exit 0
STUB
    chmod 755 "$STUB_DIR/claude"
    out=$(
        printf 'test prompt' | env PATH="$STUB_DIR:/usr/bin:/bin" \
            CLAUDE_SDK_API_KEY=test-key OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5 \
            OCTOPUS_FABLE5_NO_RETRY=1 \
            bash "$PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh" 2>/dev/null
        true
    )
    if [[ "$(grep -c '' "$CALL_LOG")" == "1" ]]; then
        test_pass
    else
        test_fail "expected single call with retry disabled, calls='$(cat "$CALL_LOG" 2>/dev/null)'"
    fi

    # ── Hook ───────────────────────────────────────────────────────────────────

    test_case "hook stays silent without pins"
    out=$(env -u OCTOPUS_OPUS_MODEL -u OCTOPUS_CLAUDE_SDK_MODEL -u OCTOPUS_CLAUDE_MODEL \
        -u CLAUDE_MODEL -u OCTOPUS_FABLE5_MODE \
        bash "$PROJECT_ROOT/hooks/fable5-inject.sh" 2>/dev/null)
    if [[ -z "$out" ]]; then
        test_pass
    else
        test_fail "expected empty stdout, got '$out'"
    fi

    test_case "hook injects context with opus pin"
    out=$(OCTOPUS_OPUS_MODEL=claude-fable-5 bash "$PROJECT_ROOT/hooks/fable5-inject.sh" 2>/dev/null)
    if [[ "$out" == *"additionalContext"* && "$out" == *"FABLE 5 MODE ACTIVE"* ]]; then
        test_pass
    else
        test_fail "expected injection, got '$out'"
    fi

    test_case "hook injects context with a Fable 5.1 pin"
    [[ "$(OCTOPUS_OPUS_MODEL=fable bash "$PROJECT_ROOT/hooks/fable5-inject.sh" 2>/dev/null)" == *"FABLE 5 MODE ACTIVE"* ]] ||
        test_fail "the session hook ignored the fable alias"
    out=$(OCTOPUS_OPUS_MODEL=claude-fable-5.1 bash "$PROJECT_ROOT/hooks/fable5-inject.sh" 2>/dev/null)
    if [[ "$out" == *"additionalContext"* && "$out" == *"FABLE 5 MODE ACTIVE"* ]]; then
        test_pass
    else
        test_fail "expected Fable 5.1 injection, got '$out'"
    fi

    test_case "hook recognizes ordinary Claude Fable pins"
    claude_override=$(OCTOPUS_CLAUDE_MODEL=claude-fable-5-1 bash "$PROJECT_ROOT/hooks/fable5-inject.sh" 2>/dev/null)
    host_override=$(CLAUDE_MODEL=claude-fable-5 bash "$PROJECT_ROOT/hooks/fable5-inject.sh" 2>/dev/null)
    if [[ "$claude_override" == *"FABLE 5 MODE ACTIVE"* && "$host_override" == *"FABLE 5 MODE ACTIVE"* ]]; then
        test_pass
    else
        test_fail "ordinary Claude pins did not activate the hook"
    fi

    test_case "SessionStart guidance and terminal banner reflect the retry opt-out"
    retry_context=$(OCTOPUS_FABLE5_MODE=auto OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5-1 \
        OCTOPUS_FABLE5_NO_RETRY=0 bash "$PROJECT_ROOT/hooks/fable5-inject.sh" |
        jq -er '.hookSpecificOutput.additionalContext')
    no_retry_context=$(OCTOPUS_FABLE5_MODE=auto OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5-1 \
        OCTOPUS_FABLE5_NO_RETRY=1 bash "$PROJECT_ROOT/hooks/fable5-inject.sh" |
        jq -er '.hookSpecificOutput.additionalContext')
    no_retry_banner=$(OCTOPUS_FABLE5_MODE=auto OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5-1 \
        OCTOPUS_FABLE5_NO_RETRY=1 bash -c \
        'log() { printf "%s\n" "$2"; }; source "$1/scripts/lib/fable5.sh"; unset _OCTO_FABLE5_BANNER_SHOWN; fable5_banner' \
        _ "$PROJECT_ROOT")
    if [[ "$retry_context" == *"can retry a refused or empty Fable dispatch once"* &&
        "$no_retry_context" == *"refusal retries are disabled by OCTOPUS_FABLE5_NO_RETRY=1"* &&
        "$no_retry_context" != *"can retry a refused or empty Fable dispatch once"* &&
        "$no_retry_banner" == *"SDK refusal retry disabled by OCTOPUS_FABLE5_NO_RETRY=1"* ]]; then
        test_pass
    else
        test_fail "Fable guidance described a retry that conflicts with the SDK setting"
    fi

    test_case "shipped Fable workflow guidance preserves opt-outs and counts the automatic retry"
    retry_guidance="- If \`OCTOPUS_FABLE5_NO_RETRY=1\` or \`OCTOPUS_FABLE5_MODE=off\`, report the refusal without another dispatch. If retries are enabled, count any SDK shim retry toward the one-retry limit."
    if grep -Fxq -- "$retry_guidance" "$PROJECT_ROOT/skills/blocks/fable5-prompting.md" &&
        grep -Fxq -- "$retry_guidance" "$PROJECT_ROOT/codex-skills/blocks/fable5-prompting.md"; then
        test_pass
    else
        test_fail "shipped Fable guidance can send a retry after an opt-out or an SDK retry"
    fi

    for setting in '' xhigh max invalid; do
        test_case "terminal banner reports the effective effort ceiling with retries disabled (${setting:-default})"
        expected_ceiling="$setting"
        case "$setting" in '' | invalid) expected_ceiling=high ;; esac
        banner=$(OCTOPUS_FABLE5_MODE=auto OCTOPUS_OPUS_MODEL=claude-fable-5-1 \
            OCTOPUS_FABLE5_NO_RETRY=1 OCTOPUS_FABLE5_MAX_EFFORT="$setting" bash -c \
            'log() { printf "%s\n" "$2"; }; source "$1/scripts/lib/fable5.sh"; unset _OCTO_FABLE5_BANNER_SHOWN; fable5_banner' \
            _ "$PROJECT_ROOT")
        if [[ "$banner" == *"Fable effort ceiling: ${expected_ceiling},"*"SDK refusal retry disabled"* ]]; then
            test_pass
        else
            test_fail "expected effort ceiling $expected_ceiling with retries disabled, got '$banner'"
        fi
    done

    test_case "hook stays silent with OCTOPUS_FABLE5_MODE=off"
    out=$(OCTOPUS_FABLE5_MODE=off OCTOPUS_OPUS_MODEL=claude-fable-5 bash "$PROJECT_ROOT/hooks/fable5-inject.sh" 2>/dev/null)
    if [[ -z "$out" ]]; then
        test_pass
    else
        test_fail "expected empty stdout with mode off, got '$out'"
    fi

    test_case "hook output is valid JSON"
    out=$(OCTOPUS_OPUS_MODEL=claude-fable-5 bash "$PROJECT_ROOT/hooks/fable5-inject.sh" 2>/dev/null)
    if python3 -I -B - 3<<<"$out" 2>/dev/null <<'PY_FABLE_JSON'
import json
import os

with os.fdopen(3) as fixture:
    json.load(fixture)
PY_FABLE_JSON
    then
        test_pass
    else
        test_fail "hook output is not valid JSON"
    fi

    test_case "hook is wired through SessionStart dispatcher"
    if grep -q 'session-start-dispatch.sh' "$PROJECT_ROOT/hooks/claude-hooks.json" \
        && grep -q 'fable5-inject.sh' "$PROJECT_ROOT/hooks/session-start-dispatch.sh"; then
        test_pass
    else
        test_fail "fable5-inject.sh not wired through SessionStart session-start-dispatch.sh"
    fi

    test_summary
}

group_fable5_escalation() {
    # Unit tests for selective Fable 5 escalation and the authorship-aware
    # reviewer flip.

    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Fable 5 escalation"

    FABLE_LIB="$PROJECT_ROOT/scripts/lib/fable5.sh"
    FEATURES_LIB="$PROJECT_ROOT/scripts/lib/features.sh"
    AGENT_UTILS="$PROJECT_ROOT/scripts/lib/agent-utils.sh"

    # Isolate the ledger and the quota-dead marker. Without this these assertions
    # read the developer's real consent state and provider health.
    export OCTOPUS_STATE_DIR="$TEST_TMP_DIR/escalation-state"
    export WORKSPACE_DIR="$TEST_TMP_DIR/escalation-workspace"
    mkdir -p "$OCTOPUS_STATE_DIR" "$WORKSPACE_DIR/state"
    echo '{}' >"$OCTOPUS_STATE_DIR/state.json"

    # Escalation must never be reachable through an inherited pin during these runs.
    unset OCTOPUS_OPUS_MODEL OCTOPUS_CLAUDE_SDK_MODEL OCTOPUS_FABLE5_ROUTING 2>/dev/null || true

    # escalate <role> [extra env assignments...] — resolve one dispatch decision in a
    # clean subshell so the per-run cap marker never leaks between cases.
    escalate() {
        local role="$1"
        shift
        env "$@" \
            OCTOPUS_STATE_DIR="$OCTOPUS_STATE_DIR" \
            WORKSPACE_DIR="$WORKSPACE_DIR" \
            bash -c "
            source '$FEATURES_LIB'
            source '$PROJECT_ROOT/scripts/lib/quota-watcher.sh'
            source '$FABLE_LIB'
            fable5_maybe_escalate 'claude-opus-5' '$role' 'claude-opus' 'grasp'
        "
    }

    test_case "escalation library functions have valid bash syntax"
    if bash -n "$FABLE_LIB"; then
        test_pass
    else
        test_fail "fable5.sh has syntax errors"
    fi

    test_case "the default policy (off) escalates nothing"
    got=$(escalate architect)
    if [[ "$got" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "without consent the model must stay claude-opus-5, got '$got'"
    fi

    # Choose the planning-and-PRDs policy for the remaining cases.
    bash -c "source '$FEATURES_LIB'; octo_features_record fable5-routing escalate 9.57.0"

    test_case "architect escalates under the escalate policy"
    got=$(escalate architect)
    if [[ "$got" == "claude-fable-5-1" ]]; then
        test_pass
    else
        test_fail "architect should escalate, got '$got'"
    fi

    test_case "the current Opus 5.5 default remains eligible for escalation"
    got=$(env OCTOPUS_STATE_DIR="$OCTOPUS_STATE_DIR" WORKSPACE_DIR="$WORKSPACE_DIR" bash -c "
    source '$FEATURES_LIB'; source '$PROJECT_ROOT/scripts/lib/quota-watcher.sh'; source '$FABLE_LIB'
    fable5_maybe_escalate 'claude-opus-5-5' 'architect' 'claude-opus' 'grasp'")
    if [[ "$got" == "claude-fable-5-1" ]]; then
        test_pass
    else
        test_fail "Opus 5.5 should remain eligible for the opted-in escalation, got '$got'"
    fi

    test_case "a saved Opus pin is not escalated"
    echo '{"providers":{"claude":{"opus":"claude-opus-5-5"}}}' >"$TEST_TMP_DIR/saved-opus.json"
    got=$(env OCTOPUS_STATE_DIR="$OCTOPUS_STATE_DIR" WORKSPACE_DIR="$WORKSPACE_DIR" \
        OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/saved-opus.json" bash -c "
    source '$FEATURES_LIB'; source '$PROJECT_ROOT/scripts/lib/quota-watcher.sh'
    source '$PROJECT_ROOT/scripts/lib/model-resolver.sh'; source '$FABLE_LIB'
    fable5_maybe_escalate 'claude-opus-5-5' 'architect' 'claude-opus' 'grasp'")
    if [[ "$got" == "claude-opus-5-5" ]]; then
        test_pass
    else
        test_fail "a saved Opus pin must stay in use, got '$got'"
    fi

    test_case "an allowlist without Fable stops the escalation before it is claimed"
    if [[ "$(escalate architect OCTOPUS_RUN_ID=allowlist-claim OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-opus-5)" == claude-opus-5 &&
          "$(escalate architect OCTOPUS_RUN_ID=allowlist-claim OCTOPUS_CLAUDE_ALLOWED_MODELS=claude-opus-5,claude-fable-5-1)" == claude-fable-5-1 &&
          "$(escalate architect OCTOPUS_RUN_ID=allowlist-claim)" == claude-opus-5 ]]; then
        test_pass
    else
        test_fail "the Claude allowlist did not decide whether Fable is claimed"
    fi

    test_case "strategist escalates to Fable 5"
    got=$(escalate strategist)
    if [[ "$got" == "claude-fable-5-1" ]]; then
        test_pass
    else
        test_fail "strategist should escalate, got '$got'"
    fi

    # The echo problem: Fable reviewing Opus-authored work is same-family agreement,
    # not an independent check. Under the default escalate policy, review stays off
    # Fable; the user can opt into it, but it is not what "escalate" buys.
    test_case "code-reviewer does not escalate under the escalate policy"
    got=$(escalate code-reviewer)
    if [[ "$got" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "code-reviewer must not escalate under 'escalate', got '$got'"
    fi

    test_case "code-reviewer DOES escalate under the escalate-reviews policy"
    got=$(escalate code-reviewer OCTOPUS_FABLE5_ROUTING=escalate-reviews)
    if [[ "$got" == "claude-fable-5-1" ]]; then
        test_pass
    else
        test_fail "the user opted into Fable reviews; expected fable, got '$got'"
    fi

    test_case "the on-demand policy escalates nothing automatically"
    got=$(escalate architect OCTOPUS_FABLE5_ROUTING=on-demand)
    if [[ "$got" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "on-demand must never auto-escalate, got '$got'"
    fi

    test_case "security-reviewer never escalates under any policy"
    got=$(escalate security-reviewer OCTOPUS_FABLE5_ROUTING=escalate-reviews)
    if [[ "$got" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "security roles must never reach Fable 5, got '$got'"
    fi

    test_case "implementer-heavy never escalates"
    got=$(escalate implementer-heavy)
    if [[ "$got" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "implementation is not judgment work, got '$got'"
    fi

    # Resolution precedence: an explicit pin is Tier 1 and outranks a release default.
    test_case "an explicit OCTOPUS_OPUS_MODEL pin suppresses escalation"
    got=$(escalate architect OCTOPUS_OPUS_MODEL=claude-opus-5)
    if [[ "$got" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "user pin must beat escalation, got '$got'"
    fi

    test_case "session env override can stand escalation down without touching the record"
    got=$(escalate architect OCTOPUS_FABLE5_ROUTING=off)
    if [[ "$got" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "OCTOPUS_FABLE5_ROUTING=off should stand down, got '$got'"
    fi

    test_case "a non-Opus model is passed through untouched"
    got=$(env OCTOPUS_STATE_DIR="$OCTOPUS_STATE_DIR" WORKSPACE_DIR="$WORKSPACE_DIR" bash -c "
    source '$FEATURES_LIB'; source '$FABLE_LIB'
    fable5_maybe_escalate 'claude-sonnet-5' 'architect' 'claude' 'grasp'")
    if [[ "$got" == "claude-sonnet-5" ]]; then
        test_pass
    else
        test_fail "only the default Opus seat may be upgraded, got '$got'"
    fi

    # Headroom is reactive: no endpoint reports remaining Fable 5 usage, so a
    # rate-limited dispatch marks the model dead and escalation stands down.
    test_case "a quota-dead Fable 5 seat stands down to Opus 5"
    printf 'claude-fable-5-1\n' >"$WORKSPACE_DIR/state/.provider-quota-dead"
    got=$(escalate architect)
    rm -f "$WORKSPACE_DIR/state/.provider-quota-dead"
    if [[ "$got" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "a dead Fable seat must fall back, got '$got'"
    fi

    # Cost containment: councils, debates and review fleets dispatch many seats.
    # Escalating each one is the spend the one-owner rule exists to prevent.
    test_case "only one escalation per run; the second judgment seat stays on Opus"
    out=$(env OCTOPUS_STATE_DIR="$OCTOPUS_STATE_DIR" WORKSPACE_DIR="$WORKSPACE_DIR" bash -c "
    source '$FEATURES_LIB'
    source '$PROJECT_ROOT/scripts/lib/quota-watcher.sh'
    source '$FABLE_LIB'
    fable5_maybe_escalate 'claude-opus-5' 'architect'   'claude-opus' 'grasp'
    fable5_maybe_escalate 'claude-opus-5' 'strategist'  'claude-opus' 'grasp'
")
    first=$(echo "$out" | sed -n 1p)
    second=$(echo "$out" | sed -n 2p)
    if [[ "$first" == "claude-fable-5-1" && "$second" == "claude-opus-5" ]]; then
        test_pass
    else
        test_fail "expected fable then opus, got '$first' then '$second'"
    fi

    test_case "separate runs sharing one session do not inherit the Fable claim"
    shared_session="shared-session-fixture"
    run_one=$(OCTOPUS_SESSION_ID="$shared_session" OCTOPUS_STATE_DIR="$OCTOPUS_STATE_DIR" WORKSPACE_DIR="$WORKSPACE_DIR" bash -c "
    source '$FEATURES_LIB'; source '$PROJECT_ROOT/scripts/lib/run-contract.sh'; source '$FABLE_LIB'
    fable5_maybe_escalate 'claude-opus-5' 'architect' 'claude-opus' 'grasp'")
    run_two=$(OCTOPUS_SESSION_ID="$shared_session" OCTOPUS_STATE_DIR="$OCTOPUS_STATE_DIR" WORKSPACE_DIR="$WORKSPACE_DIR" bash -c "
    source '$FEATURES_LIB'; source '$PROJECT_ROOT/scripts/lib/run-contract.sh'; source '$FABLE_LIB'
    fable5_maybe_escalate 'claude-opus-5' 'architect' 'claude-opus' 'grasp'")
    if [[ "$run_one" == "claude-fable-5-1" && "$run_two" == "claude-fable-5-1" ]]; then
        test_pass
    else
        test_fail "shared session leaked a prior claim: first=$run_one second=$run_two"
    fi

    # Fable 5 effort applies per tool call, so xhigh widens each step's scope at 2x
    # cost rather than extending the run.
    test_case "effort clamps xhigh to high for a Fable 5 dispatch"
    got=$(bash -c "source '$FABLE_LIB'; fable5_clamp_effort_for_model xhigh claude-fable-5")
    if [[ "$got" == "high" ]]; then
        test_pass
    else
        test_fail "expected high, got '$got'"
    fi

    test_case "Fable 5.1 effort defaults to the high cap"
    got=$(bash -c "source '$FABLE_LIB'; fable5_clamp_effort_for_model max claude-fable-5-1")
    if [[ "$got" == "high" ]]; then
        test_pass
    else
        test_fail "expected high, got '$got'"
    fi

    test_case "an explicit Fable effort cap permits xhigh without disabling guards"
    got=$(OCTOPUS_FABLE5_MAX_EFFORT=xhigh bash -c "source '$FABLE_LIB'; fable5_clamp_effort_for_model xhigh claude-fable-5-1")
    if [[ "$got" == "xhigh" ]]; then
        test_pass
    else
        test_fail "expected xhigh, got '$got'"
    fi

    # The clamp must not over-reach onto unrelated Opus work in the same run.
    test_case "effort is untouched for a non-Fable dispatch"
    got=$(bash -c "source '$FABLE_LIB'; fable5_clamp_effort_for_model xhigh claude-opus-5")
    if [[ "$got" == "xhigh" ]]; then
        test_pass
    else
        test_fail "Opus 5 xhigh must survive the clamp, got '$got'"
    fi

    test_case "escalation is wired into the dispatch path, not the model resolver"
    # The resolver caches on provider/agent/phase/role/config-cksum with no liveness
    # component, so an escalation applied there would keep serving a cached Fable
    # model after the seat was marked dead.
    if grep -q "fable5_maybe_escalate" "$PROJECT_ROOT/scripts/lib/dispatch.sh" &&
        ! grep -q "fable5_maybe_escalate" "$PROJECT_ROOT/scripts/lib/model-resolver.sh"; then
        test_pass
    else
        test_fail "escalation must be called from dispatch.sh and not model-resolver.sh"
    fi

    test_case "escalation runs before the security reroute in dispatch"
    esc_line=$(grep -n "fable5_maybe_escalate" "$PROJECT_ROOT/scripts/lib/dispatch.sh" | head -1 | cut -d: -f1)
    rer_line=$(grep -n "fable5_maybe_reroute" "$PROJECT_ROOT/scripts/lib/dispatch.sh" | head -1 | cut -d: -f1)
    if [[ -n "$esc_line" && -n "$rer_line" ]] && ((esc_line < rer_line)); then
        test_pass
    else
        test_fail "reroute must run after escalation (escalate=$esc_line reroute=$rer_line)"
    fi

    # ── Each gate pinned on its own ──────────────────────────────────────────────
    # fable5_maybe_escalate consults two gates that both reject a non-escalating
    # policy: fable5_escalation_consented and fable5_escalation_role_eligible. That
    # redundancy is deliberate, but it means an end-to-end assertion cannot fail from
    # a single-gate regression — mutating either one alone is masked by the other.
    # These cases exercise the gates directly so each is genuinely covered.

    gate() {
        env OCTOPUS_STATE_DIR="$OCTOPUS_STATE_DIR" WORKSPACE_DIR="$WORKSPACE_DIR" \
            OCTOPUS_FABLE5_ROUTING="$1" bash -c "
            source '$FEATURES_LIB'; source '$FABLE_LIB'
            $2 && echo YES || echo NO"
    }

    test_case "consent gate: only escalate and escalate-reviews consent"
    res=""
    for pol in off on-demand escalate escalate-reviews; do
        res="${res}$(gate "$pol" 'fable5_escalation_consented')|"
    done
    if [[ "$res" == "NO|NO|YES|YES|" ]]; then
        test_pass
    else
        test_fail "expected NO|NO|YES|YES| for off,on-demand,escalate,escalate-reviews; got $res"
    fi

    test_case "role gate: escalate covers judgment authoring only"
    res="$(gate escalate 'fable5_escalation_role_eligible architect')|$(gate escalate 'fable5_escalation_role_eligible strategist')|$(gate escalate 'fable5_escalation_role_eligible code-reviewer')"
    if [[ "$res" == "YES|YES|NO" ]]; then
        test_pass
    else
        test_fail "expected YES|YES|NO for architect,strategist,code-reviewer; got $res"
    fi

    test_case "role gate: escalate-reviews adds review, still not security"
    res="$(gate escalate-reviews 'fable5_escalation_role_eligible code-reviewer')|$(gate escalate-reviews 'fable5_escalation_role_eligible security-reviewer')"
    if [[ "$res" == "YES|NO" ]]; then
        test_pass
    else
        test_fail "expected YES|NO for code-reviewer,security-reviewer; got $res"
    fi

    test_case "role gate: off and on-demand make every role ineligible"
    res=""
    for pol in off on-demand; do
        for role in architect strategist code-reviewer; do
            res="${res}$(gate "$pol" "fable5_escalation_role_eligible $role")"
        done
    done
    if [[ "$res" == "NONONONONONO" ]]; then
        test_pass
    else
        test_fail "no role may be eligible under off/on-demand; got $res"
    fi

    # ── Authorship-aware reviewer flip ───────────────────────────────────────────

    # The flip only fires when the Codex CLI is present, so these cases must supply a
    # mock rather than depend on whether the host happens to have codex installed.
    # Reading the real PATH made this suite pass locally and fail on CI, where codex
    # is absent and the flip correctly stayed inert.
    flip_bin="$TEST_TMP_DIR/flip-mock-bin"
    mkdir -p "$flip_bin"
    printf '#!/usr/bin/env bash\nexit 0\n' >"$flip_bin/codex"
    chmod +x "$flip_bin/codex"

    test_case "reviewer flip is off by default"
    got=$(PATH="$flip_bin:$PATH" bash -c "source '$FEATURES_LIB' 2>/dev/null; source '$AGENT_UTILS' 2>/dev/null; get_role_mapping code-reviewer")
    if [[ "$got" == codex-review:* ]]; then
        test_pass
    else
        test_fail "default review seat should be Codex, got '$got'"
    fi

    test_case "reviewer flip moves review off the implementing vendor"
    got=$(PATH="$flip_bin:$PATH" OCTOPUS_REVIEWER_FLIP=claude bash -c "source '$FEATURES_LIB' 2>/dev/null; source '$AGENT_UTILS' 2>/dev/null; get_role_mapping code-reviewer")
    if [[ "$got" == claude-opus:* ]]; then
        test_pass
    else
        test_fail "flip should send review to the Claude opus seat, got '$got'"
    fi

    test_case "reviewer flip leaves the implementer seat on Codex"
    got=$(PATH="$flip_bin:$PATH" OCTOPUS_REVIEWER_FLIP=1 bash -c "source '$FEATURES_LIB' 2>/dev/null; source '$AGENT_UTILS' 2>/dev/null; get_role_mapping implementer")
    if [[ "$got" == codex:* ]]; then
        test_pass
    else
        test_fail "flip must not move implementation, got '$got'"
    fi

    # Without Codex the implementer already falls back off Codex, so flipping review
    # away from it would remove vendor diversity rather than create it.
    test_case "reviewer flip stays inert when the Codex CLI is absent"
    empty_bin="$TEST_TMP_DIR/flip-empty-bin"
    mkdir -p "$empty_bin"
    got=$(PATH="$empty_bin:/bin:/usr/bin" OCTOPUS_REVIEWER_FLIP=claude \
        bash -c "source '$FEATURES_LIB' 2>/dev/null; source '$AGENT_UTILS' 2>/dev/null; get_role_mapping code-reviewer")
    if [[ "$got" == codex-review:* ]]; then
        test_pass
    else
        test_fail "with no codex CLI the flip must not fire, got '$got'"
    fi

    test_summary
}

run_provider_suite "$@" -- \
    group_fable5_mode \
    group_fable5_escalation
