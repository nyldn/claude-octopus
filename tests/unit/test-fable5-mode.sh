#!/usr/bin/env bash
# Tests for Fable 5 mode detection and dispatch guards (lib/fable5.sh, v9.51).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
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
cat > "$STUB_DIR/claude" <<STUB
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
: > "$CALL_LOG"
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

test_case "shim does not retry when Fable 5 output is non-empty"
: > "$CALL_LOG"
cat > "$STUB_DIR/claude" <<STUB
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
: > "$CALL_LOG"
cat > "$STUB_DIR/claude" <<STUB
#!/usr/bin/env bash
echo "\$@" >> "$CALL_LOG"
exit 0
STUB
chmod 755 "$STUB_DIR/claude"
out=$(printf 'test prompt' | env PATH="$STUB_DIR:/usr/bin:/bin" \
    CLAUDE_SDK_API_KEY=test-key OCTOPUS_CLAUDE_SDK_MODEL=claude-fable-5 \
    OCTOPUS_FABLE5_NO_RETRY=1 \
    bash "$PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh" 2>/dev/null; true)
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
out=$(OCTOPUS_OPUS_MODEL=claude-fable-5-1 bash "$PROJECT_ROOT/hooks/fable5-inject.sh" 2>/dev/null)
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
    case "$setting" in ''|invalid) expected_ceiling=high ;; esac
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
if printf '%s' "$out" | python3 -c 'import json,sys; json.load(sys.stdin)' 2>/dev/null; then
    test_pass
else
    test_fail "hook output is not valid JSON"
fi

test_case "hook is registered in SessionStart"
if grep -q 'fable5-inject.sh' "$PROJECT_ROOT/hooks/claude-hooks.json"; then
    test_pass
else
    test_fail "fable5-inject.sh not registered in hooks.json"
fi

test_summary
