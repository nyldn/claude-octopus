#!/usr/bin/env bash
# PostToolUse dispatch and workflow hook contracts.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

post_tool_dispatch_cases() {
    # Tests for the PostToolUse dispatcher hook (hooks/post-tool-dispatch.sh).


    test_suite "PostToolUse dispatcher"

    HOOK="$PROJECT_ROOT/hooks/post-tool-dispatch.sh"

    SESSION="test-ptd-$$"
    DEBOUNCE_FILE="/tmp/octopus-compress-debounce-${SESSION}.count"
    DEFAULT_OFF_DEBOUNCE="/tmp/octopus-compress-debounce-${SESSION}-default-off.count"
    CTX_BRIDGE="/tmp/octopus-ctx-${SESSION}-default-off.json"
    CTX_DEBOUNCE="/tmp/octopus-ctx-debounce-${SESSION}-default-off.count"
    CTX_SEVERITY="/tmp/octopus-ctx-severity-${SESSION}-default-off.level"
    if [[ -n "${_CT_SUPERVISED_ROOT:-}" ]]; then
        printf '%s\n' "$DEBOUNCE_FILE" "$DEFAULT_OFF_DEBOUNCE" "$CTX_BRIDGE" "$CTX_DEBOUNCE" "$CTX_SEVERITY" \
            >> "$_CT_SUPERVISED_ROOT/.cleanup-paths"
    fi
    trap 'rm -f -- "$DEBOUNCE_FILE" "$DEFAULT_OFF_DEBOUNCE" "$CTX_BRIDGE" "$CTX_DEBOUNCE" "$CTX_SEVERITY"; cleanup_test_environment' EXIT

    # Build a >3000-char, >40-line, non-timestamped payload so output-compressor.sh
    # classifies it as "verbose" and produces a compressed summary.
    build_verbose_payload() {
        local i
        for i in $(seq 1 80); do
            echo "line ${i}: some verbose tool output that is not a timestamped log entry"
        done
    }

    test_case "emits hookSpecificOutput (not legacy root decision) when a sub-hook adds context"
    rm -f -- "$DEBOUNCE_FILE"

    PAYLOAD="$(build_verbose_payload)"
    output=""
    # output-compressor.sh only analyzes every 3rd call (debounce); drive it there.
    for _ in 1 2 3; do
        output="$(printf '%s' "$PAYLOAD" | env -u CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID="$SESSION" OCTOPUS_COMPRESS_ENABLED=true bash "$HOOK")"
    done
    rm -f -- "$DEBOUNCE_FILE"

    if [[ "$output" == *'"hookSpecificOutput":{"hookEventName":"PostToolUse"'* ]] \
       && [[ "$output" == *'"additionalContext"'* ]] \
       && [[ "$output" != '{"decision"'* ]]; then
        test_pass
    else
        test_fail "expected nested hookSpecificOutput.additionalContext, got: ${output:-<empty>}"
    fi

    test_case "output is valid JSON per the current hook schema"
    if command -v jq &>/dev/null; then
        if [[ -n "$output" ]] && echo "$output" | jq -e '.hookSpecificOutput.additionalContext' >/dev/null 2>&1 \
           && ! echo "$output" | jq -e '.decision' >/dev/null 2>&1; then
            test_pass
        else
            test_fail "output did not parse as the expected schema: ${output:-<empty>}"
        fi
    else
        test_skip "jq not available"
    fi

    test_case "emits nothing (pass-through) when no sub-hook has context to add"
    output="$(printf 'ok' | bash "$HOOK")"
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "expected silence for small/uninteresting output, got: ${output:-<empty>}"
    fi


    test_case "large output is also silent when compression is not opted in"
    output="$(build_verbose_payload | CLAUDE_SESSION_ID="$SESSION-default-off" bash "$HOOK")"
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "expected default silence for large output, got: ${output:-<empty>}"
    fi

    test_case "statusline bridge alone does not activate context injection"
    rm -f -- "$CTX_BRIDGE" "$CTX_DEBOUNCE" "$CTX_SEVERITY"
    printf '{"used_pct":85}\n' > "$CTX_BRIDGE"
    output_off="$(printf 'ok' | env -u CLAUDE_CODE_SESSION_ID -u OCTOPUS_CONTEXT_AWARENESS CLAUDE_SESSION_ID="$SESSION-default-off" bash "$HOOK")"
    output_on="$(printf 'ok' | env -u CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID="$SESSION-default-off" OCTOPUS_CONTEXT_AWARENESS=on bash "$HOOK")"
    rm -f -- "$CTX_BRIDGE" "$CTX_DEBOUNCE" "$CTX_SEVERITY"
    if [[ -z "$output_off" && "$output_on" == *'"additionalContext"'* ]]; then
        test_pass
    else
        test_fail "expected silent opt-out and context on opt-in, got off=${output_off:-<empty>} on=${output_on:-<empty>}"
    fi

    test_case "installed dispatcher subscribes to the tools it handles"
    if jq -e '.hooks.PostToolUse | length == 1 and (.[0].hooks | length == 1) and (.[0].hooks[0].command == "\"${CLAUDE_PLUGIN_ROOT}/hooks/post-tool-dispatch.sh\"") and
    (.[0].matcher | split("|") | index("Bash") != null and index("Read") != null and index("WebFetch") != null and index("Grep") != null and index("TaskUpdate") != null)' \
        "$PROJECT_ROOT/hooks/claude-hooks.json" >/dev/null; then test_pass; else test_fail "manifest omits supported tools or retains split PostToolUse entries"; fi

    test_case "dispatcher passes protocol session identity to child hooks"
    fixture="$TEST_TMP_DIR/dispatch-root"
    mkdir -p "$fixture/hooks" "$fixture/scripts/lib"
    cp "$PROJECT_ROOT/scripts/lib/hook-activation.sh" "$fixture/scripts/lib/"
    printf '%s\n' '#!/usr/bin/env bash' 'printf "%s" "${CLAUDE_SESSION_ID:-missing}" > "$SESSION_CAPTURE"' > "$fixture/hooks/strategy-rotation.sh"
    capture="$TEST_TMP_DIR/session-id"
    env -u CLAUDE_SESSION_ID -u CLAUDE_CODE_SESSION_ID CLAUDE_PLUGIN_ROOT="$fixture" \
        OCTO_STRATEGY_ROTATION=on SESSION_CAPTURE="$capture" bash "$HOOK" <<< '{"session_id":"protocol-session"}'
    if [[ "$(cat "$capture")" == protocol-session ]]; then test_pass; else test_fail "child lost protocol session identity"; fi

    test_summary
}

github_work_queue_hook_cases() {
    # Tests for the periodic GitHub work queue reminder hook.



    test_suite "GitHub work queue hook"

    HOOK="$PROJECT_ROOT/hooks/github-work-queue-watch.sh"
    HOOKS_JSON="$PROJECT_ROOT/hooks/claude-hooks.json"

    test_case "hook exists and is executable"
    if [[ -x "$HOOK" ]]; then
        test_pass
    else
        test_fail "github-work-queue-watch.sh missing or not executable"
    fi

    test_case "hook is registered on UserPromptSubmit (via user-prompt-dispatch.sh)"
    if jq -e '(.hooks // .) | .UserPromptSubmit[]?.hooks[]? | select(.command | contains("user-prompt-dispatch.sh"))' "$HOOKS_JSON" >/dev/null \
        && grep -q 'github-work-queue-watch.sh' "$PROJECT_ROOT/hooks/user-prompt-dispatch.sh"; then
        test_pass
    else
        test_fail "github-work-queue-watch.sh not wired through UserPromptSubmit user-prompt-dispatch.sh"
    fi

    test_case "hook is silent unless explicitly enabled"
    output=$(HOME="$TEST_TMP_DIR/github-work-queue-default-off" "$HOOK" <<<'{"prompt":"what should we work on"}')
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "default hook output: $output"
    fi

    mock_bin="$TEST_TMP_DIR/github-work-queue-bin"
    mock_home="$TEST_TMP_DIR/github-work-queue-home"
    mkdir -p "$mock_bin" "$mock_home"
    cat > "$mock_bin/gh" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == "auth" ]]; then
  exit 0
fi
if [[ "$1" == "issue" && "$2" == "view" ]]; then
  echo "#370 Native provider allowlist - https://github.com/nyldn/claude-octopus/issues/370"
  exit 0
fi
if [[ "$1" == "issue" && "$2" == "list" ]]; then
  echo "#370 Native provider allowlist - https://github.com/nyldn/claude-octopus/issues/370"
  exit 0
fi
if [[ "$1" == "pr" && "$2" == "list" ]]; then
  echo "#372 symlink self-loop - https://github.com/nyldn/claude-octopus/pull/372"
  exit 0
fi
exit 1
SH
    chmod +x "$mock_bin/gh"

    test_case "hook emits open issues and PRs as additional context"
    output=$(cd "$PROJECT_ROOT" && HOME="$mock_home" PATH="$mock_bin:$PATH" OCTOPUS_GITHUB_WORK_QUEUE=on OCTOPUS_GITHUB_WORK_QUEUE_FORCE=1 OCTOPUS_GITHUB_WORK_QUEUE_ISSUE=370 "$HOOK" <<'JSON'
{"prompt":"what should we work on"}
JSON
    )
    if assert_contains "$output" "additionalContext" "hook returns context" &&
       assert_contains "$output" "#370 Native provider allowlist" "hook includes focus issue" &&
       assert_contains "$output" "Open PRs" "hook includes open PR section" &&
       assert_contains "$output" "only push/comment/merge after the user asks" "hook stays non-destructive"; then
        test_pass
    fi

    test_case "hook debounces repeated checks"
    debounce_home="$TEST_TMP_DIR/github-work-queue-debounce-home"
    mkdir -p "$debounce_home"
    first=$(cd "$PROJECT_ROOT" && HOME="$debounce_home" PATH="$mock_bin:$PATH" OCTOPUS_GITHUB_WORK_QUEUE=on "$HOOK" <<'JSON'
{"prompt":"first"}
JSON
    )
    second=$(cd "$PROJECT_ROOT" && HOME="$debounce_home" PATH="$mock_bin:$PATH" OCTOPUS_GITHUB_WORK_QUEUE=on "$HOOK" <<'JSON'
{"prompt":"second"}
JSON
    )
    if assert_contains "$first" "Open upstream work exists" "first run surfaces queue" &&
       assert_not_contains "$second" "Open upstream work exists" "second run is debounced"; then
        test_pass
    fi

    test_summary
}

subagent_stop_gate_cases() {
    # Tests for the SubagentStop gate hook (quality/cost/verdict pre-screen).


    test_suite "SubagentStop gate"

    HOOK="$PROJECT_ROOT/hooks/subagent-stop-gate.sh"
    TMP_DIR="$TEST_TMP_DIR/subagent-stop-workspace"
    mkdir -p "$TMP_DIR"

    run_hook() {
        local payload="$1"; shift
        printf '%s\n' "$payload" | OCTOPUS_WORKSPACE="$TMP_DIR" "$@" bash "$HOOK"
    }

    USAGE_LOG="$TMP_DIR/usage/subagent-usage.jsonl"

    test_case "logs usage record with provider attribution and selected model"
    run_hook '{"agent_id":"a1","agent_type":"codex-research","model":"gpt-5.6-terra","last_assistant_message":"## Findings\n- OAuth flow verified, SUCCESS"}' env >/dev/null
    if [[ -f "$USAGE_LOG" ]] \
       && grep -q '"provider": "codex"' "$USAGE_LOG" \
       && grep -q '"model": "gpt-5.6-terra"' "$USAGE_LOG"; then
        test_pass
    else
        test_fail "expected usage log with provider/model, got: $(cat "$USAGE_LOG" 2>/dev/null || echo '<missing>')"
    fi

    test_case "quality score is a bounded integer"
    score=$(python3 -c "
import json
r = [json.loads(l) for l in open('$USAGE_LOG')][-1]
print(r['quality'])")
    if [[ "$score" =~ ^[0-9]+$ ]] && (( score >= 0 && score <= 100 )); then
        test_pass
    else
        test_fail "expected 0-100 integer quality score, got: $score"
    fi

    test_case "claude-sdk agent_type attributes to claude-sdk, not claude"
    run_hook '{"agent_id":"a2","agent_type":"claude-sdk-agent","last_assistant_message":"done"}' env >/dev/null
    if grep -q '"provider": "claude-sdk"' "$USAGE_LOG"; then
        test_pass
    else
        test_fail "expected provider claude-sdk in usage log"
    fi

    test_case "non-strict mode never blocks a malformed verdict"
    output=$(run_hook '{"agent_id":"a3","agent_type":"agy","last_assistant_message":"## Verdict\nno clear outcome here"}' env)
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "expected empty output (allow), got: $output"
    fi

    test_case "strict mode blocks a verdict block without a verdict token"
    output=$(run_hook '{"agent_id":"a4","agent_type":"agy","last_assistant_message":"## Verdict\nno clear outcome here"}' env OCTOPUS_SUBAGENT_GATE_STRICT=true)
    if [[ "$output" == *'"decision": "block"'* && "$output" == *"verdict"* ]]; then
        test_pass
    else
        test_fail "expected block decision for malformed verdict, got: ${output:-<empty>}"
    fi

    test_case "strict mode allows a well-formed verdict"
    output=$(run_hook '{"agent_id":"a5","agent_type":"agy","last_assistant_message":"## Verdict\nAPPROVE — implementation is sound and tested."}' env OCTOPUS_SUBAGENT_GATE_STRICT=true)
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "expected allow for APPROVE verdict, got: $output"
    fi

    test_case "strict mode enforces the quality floor"
    output=$(run_hook '{"agent_id":"a6","agent_type":"codex","last_assistant_message":"err"}' env OCTOPUS_SUBAGENT_GATE_STRICT=true OCTOPUS_SUBAGENT_MIN_QUALITY=50)
    if [[ "$output" == *'"decision": "block"'* && "$output" == *"quality score"* ]]; then
        test_pass
    else
        test_fail "expected block below quality floor, got: ${output:-<empty>}"
    fi

    test_case "empty stdin exits 0 without writing"
    before=$(wc -l < "$USAGE_LOG")
    printf '' | OCTOPUS_WORKSPACE="$TMP_DIR" bash "$HOOK"
    after=$(wc -l < "$USAGE_LOG")
    if [[ "$before" == "$after" ]]; then
        test_pass
    else
        test_fail "empty input should not append usage records"
    fi

    test_summary
}

# The shipped hooks use these session-keyed files outside TMPDIR.
cleanup_test_group_fixtures() {
    rm -f -- "/tmp/octopus-compress-debounce-test-ptd-$$.count" \
        "/tmp/octopus-compress-debounce-test-ptd-$$-default-off.count" \
        "/tmp/octopus-ctx-test-ptd-$$-default-off.json" \
        "/tmp/octopus-ctx-debounce-test-ptd-$$-default-off.count" \
        "/tmp/octopus-ctx-severity-test-ptd-$$-default-off.level"
}

run_isolated_test_groups --supervised \
    post_tool_dispatch_cases \
    github_work_queue_hook_cases \
    subagent_stop_gate_cases
