#!/usr/bin/env bash
# Council roster selection and provider dispatch.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

# Fixture assignments are read by the sourced production functions.
# shellcheck disable=SC2034
council_chair_fallback_cap_cases() {
    # Chair fallback dispatches at most OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX attempts.
    #
    # When the chair's answer was not accepted, council_run_chair_fallback re-ran the
    # full advice prompt under up to five synthesis-capable personas in turn. Each
    # had the same prompt and evidence, so a chair rejected as blind was followed by
    # rejected attempts that never reached seats[]: a live quick council spent
    # $0.77 of $1.23 on five of them. Attempts are now capped (default 1) and
    # counted in summary.json quorum.chair_fallback_attempts.

    test_suite "Council chair fallback cap"

    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/council.sh"

    # Every dispatched attempt answers without a verdict or evidence, so it is
    # rejected; the call counter shows how many attempts ran.
    run_fallback() {
        local d; d="$(mktemp -d "${TEST_TMP_DIR:-/tmp}/chair-cap.XXXXXX")"
        mkdir -p "$d/responses" "$d/stderr"
        COUNCIL_RUN_DIR="$d"
        COUNCIL_SEAT_RECORDS_JSON='[{"persona":"strategy-analyst","seat":"chair","status":"blind"}]'
        COUNCIL_PROVIDER_STATUS_JSON='{"claude":"available"}'
        COUNCIL_TIMEOUT_WARNINGS="" COUNCIL_QUOTA_LIMITED_SEATS=""
        COUNCIL_CHAIR_RESPONSE_RECEIVED="false" COUNCIL_CHAIR_FALLBACK_USED="false"
        COUNCIL_CHAIR_FALLBACK_PERSONA="" COUNCIL_CHAIR_FALLBACK_ATTEMPTS=0
        printf '0' > "$d/calls"
        council_pick_provider() { printf 'claude'; }
        council_roster_entry_json() {
            jq -cn --arg persona "$1" --arg provider "$2" '{persona:$persona,provider:$provider,provider_org:"anthropic",model:"sonnet",seat:"member"}'
        }
        council_dispatch_member_detached() {
            printf '%s' "$(( $(cat "$COUNCIL_RUN_DIR/calls") + 1 ))" > "$COUNCIL_RUN_DIR/calls"
            printf 'ok\n' > "$3"
            return 0
        }
        council_run_chair_fallback sha256:test 2> "$d/err" || true
        unset -f council_pick_provider council_roster_entry_json council_dispatch_member_detached
        CALLS="$(cat "$d/calls")"
        ERR="$(cat "$d/err")"
    }

    assert_summary_attempts() {
        local expected="$1"
        test_case "Council summary reports $expected dispatched fallback attempt(s) in quorum"
        if (COUNCIL_ROSTER_JSON="$COUNCIL_SEAT_RECORDS_JSON" COUNCIL_MAX_COST=1 \
            COUNCIL_RESOLVED_MEMBERS=3 council_write_summary_json partial) &&
            jq -e --argjson expected "$expected" \
                '.quorum.chair_fallback_attempts == $expected' "$COUNCIL_RUN_DIR/summary.json" >/dev/null; then
            test_pass
        else
            test_fail "unexpected quorum: $(jq -c .quorum "$COUNCIL_RUN_DIR/summary.json" 2>/dev/null || true)"
        fi
    }

    unset OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX
    council_reset_defaults
    test_case "by default a rejected chair gets one fallback attempt, not five"
    run_fallback
    if [[ "$CALLS" == 1 && "$COUNCIL_CHAIR_FALLBACK_ATTEMPTS" == 1 && "$ERR" == *"chair fallback stopped after 1 dispatched attempt"* ]]; then
        test_pass
    else
        test_fail "calls=$CALLS attempts=$COUNCIL_CHAIR_FALLBACK_ATTEMPTS err=$ERR"
    fi
    assert_summary_attempts 1

    test_case "OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX raises, removes or rejects the cap"
    OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX=3 run_fallback; three="$CALLS"
    OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX=0 run_fallback; zero="$CALLS"
    OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX=9 run_fallback; all="$CALLS"
    OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX=lots run_fallback; bad="$CALLS"
    if [[ "$three" == 3 && "$zero" == 0 && "$all" == 5 && "$bad" == 1 ]]; then
        test_pass
    else
        test_fail "max3=$three max0=$zero max9=$all invalid=$bad"
    fi
    for input in 18446744073709551616 00018446744073709551616; do
        test_case "chair fallback clamps oversized decimal limit $input to five"
        OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX="$input" run_fallback
        if [[ "$CALLS" == 5 && "$COUNCIL_CHAIR_FALLBACK_ATTEMPTS" == 5 ]]; then
            test_pass
        else
            test_fail "calls=$CALLS attempts=$COUNCIL_CHAIR_FALLBACK_ATTEMPTS"
        fi
    done

    test_case "chair fallback accepts zero-padded decimal limits"
    OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX=0003 run_fallback; padded_three="$CALLS"
    OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX=0000 run_fallback; padded_zero="$CALLS"
    if [[ "$padded_three" == 3 && "$padded_zero" == 0 ]]; then
        test_pass
    else
        test_fail "max0003=$padded_three max0000=$padded_zero"
    fi

    OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX=0 run_fallback
    assert_summary_attempts 0

    test_case "with new attempts disabled, an accepted advice response is still reused"
    d="$(mktemp -d "${TEST_TMP_DIR:-/tmp}/chair-reuse.XXXXXX")"; mkdir -p "$d/responses"
    printf 'review\n' > "$d/responses/03-code-reviewer.md"
    COUNCIL_RUN_DIR="$d"
    COUNCIL_SEAT_RECORDS_JSON='[{"persona":"code-reviewer","status":"responded"}]'
    COUNCIL_CHAIR_RESPONSE_RECEIVED="false" COUNCIL_CHAIR_FALLBACK_USED="false"
    COUNCIL_CHAIR_FALLBACK_PERSONA="" COUNCIL_CHAIR_FALLBACK_ATTEMPTS=0
    council_contribution_record_json() { printf '{"validation_result":"valid-grounded","grounding":{}}\n'; }
    council_response_is_substantive() { return 0; }
    council_pick_provider() { printf 'claude'; }
    council_provider_is_available() { return 0; }
    council_dispatch_member_detached() { printf 'dispatched\n' >> "$COUNCIL_RUN_DIR/dispatched"; return 1; }
    rc=0; OCTOPUS_COUNCIL_CHAIR_FALLBACK_MAX=0 council_run_chair_fallback sha256:test 2>/dev/null || rc=$?
    reused="$COUNCIL_CHAIR_FALLBACK_PERSONA"
    unset -f council_contribution_record_json council_response_is_substantive council_pick_provider \
        council_provider_is_available council_dispatch_member_detached
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/council.sh"
    if [[ "$rc" == 0 && "$reused" == code-reviewer && ! -e "$d/dispatched" ]]; then
        test_pass
    else
        test_fail "rc=$rc persona=$reused dispatched=$(cat "$d/dispatched" 2>/dev/null)"
    fi

    test_case "council_reset_defaults clears the attempt count"
    COUNCIL_CHAIR_FALLBACK_ATTEMPTS=4
    council_reset_defaults >/dev/null 2>&1 || true
    if [[ "$COUNCIL_CHAIR_FALLBACK_ATTEMPTS" == 0 ]]; then test_pass; else test_fail "attempts=$COUNCIL_CHAIR_FALLBACK_ATTEMPTS"; fi

    test_summary
}

# Fixture assignments are read by the sourced production functions.
# shellcheck disable=SC2034
council_claude_seat_cache_cases() {
    # Council Claude seats start with project and local settings only.
    #
    # A council Claude seat loaded the user's plugins, hooks and MCP servers, which
    # made Claude Code's system prompt differ from call to call, so every seat
    # re-wrote 10-30k tokens of prompt cache. Measured on claude-haiku-4-5: two
    # identical calls with user settings re-wrote 10-12k tokens each; with
    # --setting-sources project,local --strict-mcp-config the second call read the
    # whole 21k prefix from cache and cost about a tenth as much.

    unset _OCTOPUS_COUNCIL_SEAT OCTOPUS_COUNCIL_CLAUDE_USER_SETTINGS OCTOPUS_COUNCIL_SEAT_USAGE _OCTOPUS_SEAT_USAGE_FILE

    test_suite "Council Claude seat cache isolation"

    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/secure.sh"

    WORK="$(mktemp -d "${TEST_TMP_DIR:-/tmp}/seat-cache.XXXXXX")"
    export CLAUDE_CONFIG_DIR="$WORK/config"
    mkdir -p "$CLAUDE_CONFIG_DIR"
    printf '{"enabledPlugins":{"x@y":true}}\n' > "$CLAUDE_CONFIG_DIR/settings.json"

    args() { OCTOPUS_COUNCIL_CLAUDE_USER_SETTINGS=0 octo_council_claude_isolation_args "$@" | tr '\n' ' '; }

    test_case "default keeps user plugins and MCP servers in the seat"
    rc_default=0
    _OCTOPUS_COUNCIL_SEAT=1 octo_council_claude_isolation_args claude claude --print >/dev/null || rc_default=$?
    if [[ "$rc_default" == 1 ]]; then test_pass; else test_fail "rc=$rc_default"; fi

    test_case "a council claude seat gets project/local settings and no MCP servers"
    got="$(_OCTOPUS_COUNCIL_SEAT=1 args claude claude --print --model m)"
    if [[ "$got" == "--setting-sources project,local --strict-mcp-config " ]]; then test_pass; else test_fail "got=[$got]"; fi

    test_case "flags already present are not repeated"
    got="$(_OCTOPUS_COUNCIL_SEAT=1 args claude claude --setting-sources project,local --print)"
    got2="$(_OCTOPUS_COUNCIL_SEAT=1 args claude claude --mcp-config x.json --print)"
    if [[ "$got" == "--strict-mcp-config " && "$got2" == "--setting-sources project,local " ]]; then
        test_pass
    else
        test_fail "got=[$got] got2=[$got2]"
    fi

    test_case "non-council dispatches, other providers and the opt-out run unchanged"
    rc_none=0; args claude claude --print >/dev/null || rc_none=$?
    rc_sdk=0; _OCTOPUS_COUNCIL_SEAT=1 args claude-sdk claude --print >/dev/null || rc_sdk=$?
    rc_codex=0; _OCTOPUS_COUNCIL_SEAT=1 args codex codex exec >/dev/null || rc_codex=$?
    rc_noprint=0; _OCTOPUS_COUNCIL_SEAT=1 args claude claude --version >/dev/null || rc_noprint=$?
    rc_opt=0; _OCTOPUS_COUNCIL_SEAT=1 OCTOPUS_COUNCIL_CLAUDE_USER_SETTINGS=1 octo_council_claude_isolation_args claude claude --print >/dev/null || rc_opt=$?
    if [[ "$rc_none$rc_sdk$rc_codex$rc_noprint$rc_opt" == 11111 ]]; then
        test_pass
    else
        test_fail "rc none=$rc_none sdk=$rc_sdk codex=$rc_codex noprint=$rc_noprint opt-out=$rc_opt"
    fi

    test_case "user settings that affect seat behavior are kept"
    kept=""
    for settings in '{"apiKeyHelper":"/bin/key"}' '{"env":{"CLAUDE_CODE_USE_BEDROCK":"1"}}' \
                    '{"env":{"ANTHROPIC_BASE_URL":"https://proxy"}}' '{"env":{"AWS_PROFILE":"p"}}' \
                    '{"env":{"MAX_THINKING_TOKENS":"1000"}}' '{"permissions":{"deny":["Write"]}}' \
                    '{"hooks":{"PreToolUse":[]}}' 'not json' '{} {}' ''; do
        printf '%s\n' "$settings" > "$CLAUDE_CONFIG_DIR/settings.json"
        _OCTOPUS_COUNCIL_SEAT=1 args claude claude --print >/dev/null && kept+=n || kept+=y
    done
    printf '{}\n' > "$CLAUDE_CONFIG_DIR/settings.json"
    plain=0; _OCTOPUS_COUNCIL_SEAT=1 args claude claude --print >/dev/null || plain=$?
    rm -f "$CLAUDE_CONFIG_DIR/settings.json"
    missing=0; _OCTOPUS_COUNCIL_SEAT=1 args claude claude --print >/dev/null || missing=$?
    if [[ "$kept" == yyyyyyyyyy && "$plain" == 0 && "$missing" == 0 ]]; then
        test_pass
    else
        test_fail "kept=$kept plain=$plain missing=$missing"
    fi

    test_case "run_agent_sync records and executes the same isolation and usage flags"
    argv_file="$WORK/argv"
    (
        fake="$WORK/claude"
        cat > "$fake" <<EOF
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' "\$@" > "$argv_file"
printf '%s\n' '{"type":"result","result":"answer","total_cost_usd":0.01}'
EOF
        chmod 755 "$fake"
        export RESULTS_DIR="$WORK/results"; mkdir -p "$RESULTS_DIR"
        log() { :; }
        classify_task() { printf 'standard\n'; }
        get_role_for_context() { printf 'reviewer\n'; }
        apply_persona() { printf '%s\n' "$2"; }
        load_earned_skills() { :; }
        build_provider_context() { :; }
        enforce_context_budget() { printf '%s\n' "$1"; }
        get_agent_model() { printf 'fixture-model\n'; }
        estimate_agent_call_cost() { printf '0.000000\n'; }
        check_provider_health() { return 0; }
        record_agent_call() { :; }
        get_agent_command() { printf '%s --print --model m\n' "$fake"; }
        build_provider_env() { PROVIDER_ENV_ARRAY=(); }
        run_with_timeout() { shift; "$@"; }
        stop_quota_watcher() { :; }
        update_agent_status() { :; }
        octo_estimate_tokens_for_file() { printf '0\n'; }
        write_agent_status() { :; }
        _OCTOPUS_COUNCIL_SEAT=1 OCTOPUS_COUNCIL_CLAUDE_USER_SETTINGS=0 \
            OCTOPUS_PERSISTENCE_AVAILABLE=true _OCTOPUS_SEAT_USAGE_FILE="$WORK/usage.jsonl" \
            run_agent_sync claude 'review this change' 30 reviewer council >/dev/null 2>&1
    )
    expected=$'--print\n--model\nm\n--setting-sources\nproject,local\n--strict-mcp-config\n--output-format\njson'
    if [[ "$(cat "$argv_file")" == "$expected" && \
          "$(jq -r '.plan.argv[1:][]' "$WORK/results/dispatch-plans.jsonl")" == "$expected" ]] && \
       jq -e '.cost_usd == 0.01' "$WORK/usage.jsonl" >/dev/null; then
        test_pass
    else
        test_fail "argv=$(cat "$argv_file" 2>/dev/null)"
    fi

    test_summary
}

# Fixture assignments are read by the sourced production functions.
# shellcheck disable=SC2034
council_host_self_dispatch_cases() {
    # Regression checks for #1103: a Claude host must dispatch its council seats
    # instead of marking them host-native, while Codex-within-Codex and Windows/Git
    # Bash keep the recursion guard from #444.



    # shellcheck source=/dev/null
    test_suite "council host self-dispatch"

    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/plugin-root.sh"
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/council.sh"

    # Stub provider CLIs so detection sees them installed.
    STUB_BIN="$TEST_TMP_DIR/bin"
    mkdir -p "$STUB_BIN"
    for cli in claude codex agy; do
        printf '#!/usr/bin/env bash\nexit 0\n' > "$STUB_BIN/$cli"
        chmod +x "$STUB_BIN/$cli"
    done
    PATH="$STUB_BIN:$PATH"

    status_of() {
        jq -r --arg p "$1" '.[$p] // "missing"' <<< "$COUNCIL_PROVIDER_STATUS_JSON"
    }

    test_case "a Claude host dispatches claude seats instead of marking them host-native"
    octo_is_windows_git_bash() { return 1; }
    OCTOPUS_HOST="claude" COUNCIL_PROVIDERS="claude,codex,agy" council_detect_providers
    if [[ "$(status_of claude)" == "available" && "$(status_of codex)" == "available" ]]; then
        test_pass
    else
        test_fail "claude=$(status_of claude) codex=$(status_of codex); expected both available"
    fi

    test_case "a Codex host keeps the host-native guard for codex (#444)"
    OCTOPUS_HOST="codex" COUNCIL_PROVIDERS="claude,codex,agy" council_detect_providers
    if [[ "$(status_of codex)" == "host-native" && "$(status_of claude)" == "available" ]]; then
        test_pass
    else
        test_fail "codex=$(status_of codex) claude=$(status_of claude); expected codex host-native"
    fi

    test_case "Windows/Git Bash keeps the host-native guard for a Claude host"
    octo_is_windows_git_bash() { return 0; }
    OCTOPUS_HOST="claude" COUNCIL_PROVIDERS="claude,codex,agy" council_detect_providers
    if [[ "$(status_of claude)" == "host-native" ]]; then
        test_pass
    else
        test_fail "claude=$(status_of claude) on Windows/Git Bash; expected host-native"
    fi
    octo_is_windows_git_bash() { return 1; }

    test_case "extra seats prefer a responsive provider over a host-native one"
    COUNCIL_PROVIDERS="codex,agy"
    COUNCIL_PROVIDER_STATUS_JSON='{"codex":"host-native","agy":"available"}'
    # Every model family already has a seat, so the pick falls through to the
    # fill loops that previously returned the first listed (host-native) provider.
    council_roster_has_model_family() { return 0; }
    picked="$(council_pick_provider "codex")"
    if [[ "$picked" == "agy" ]]; then
        test_pass
    else
        test_fail "extra seat went to '$picked'; expected the responsive provider agy"
    fi

    test_case "a host-native provider is still used when it is the only one available"
    # Prefer a missing provider so the trailing `echo "$preferred"` fallback cannot
    # satisfy this check; only the availability loops can return codex.
    COUNCIL_PROVIDERS="codex"
    COUNCIL_PROVIDER_STATUS_JSON='{"codex":"host-native","agy":"missing"}'
    picked="$(council_pick_provider "agy")"
    if [[ "$picked" == "codex" ]]; then
        test_pass
    else
        test_fail "sole host-native provider was not picked: '$picked'"
    fi

    test_summary
}

council_model_selection_fixes_cases() {
    # Regression tests for PR #600 (agy model-validation stdin leak, the
    # council_pick_provider diversity short-circuit) and issue #599 problem 3
    # (roster entries recording the persona's pinned model instead of the model
    # dispatch actually resolves for the seated provider). Every test fails on
    # the corresponding pre-fix code (verified) — they are not string greps.


    test_suite "council model selection fixes (#600)"


    # ── agy stdin leak ─────────────────────────────────────────────────────────
    # The real agy CLI consumes stdin. When validate_agy_model_name ran
    # `agy models` inside a command substitution with the parent's stdin attached
    # to a prompt pipe, agy ate the prompt and returned chat output instead of a
    # model list, so valid pins were rejected. The mock reproduces that behavior:
    # with data on stdin it returns garbage; with empty stdin (the </dev/null fix)
    # it returns the model list.
    STUB_BIN="$TEST_TMP_DIR/bin"
    mkdir -p "$STUB_BIN"
    cat > "$STUB_BIN/agy" <<'MOCK_AGY'
#!/usr/bin/env bash
if [[ "${1:-}" == "models" ]]; then
    stdin_content="$(cat)"
    if [[ -n "$stdin_content" ]]; then
        echo "I received your prompt: $stdin_content"
        exit 0
    fi
    printf '%s\n' \
        'Gemini 3.5 Flash (Low)' \
        'Claude Sonnet 4.6 (Thinking)'
    exit 0
fi
exit 0
MOCK_AGY
    chmod 755 "$STUB_BIN/agy"

    test_case "agy model pin validates even when parent stdin is a pipe"
    if printf 'council prompt payload' | env PATH="$STUB_BIN:$PATH" bash -c '
    log() { :; }
    source "'"$PROJECT_ROOT"'/scripts/lib/model-resolver.sh" 2>/dev/null
    validate_agy_model_name "Gemini 3.5 Flash (Low)"
' 2>/dev/null; then
        test_pass
    else
        test_fail "pin rejected under piped stdin — agy models consumed the prompt (stdin leak regressed)"
    fi

    test_case "agy model pin still rejects unknown labels"
    if printf 'payload' | env PATH="$STUB_BIN:$PATH" bash -c '
    log() { :; }
    source "'"$PROJECT_ROOT"'/scripts/lib/model-resolver.sh" 2>/dev/null
    validate_agy_model_name "Nonexistent Model (Ultra)"
' 2>/dev/null; then
        test_fail "unknown model label was accepted"
    else
        test_pass
    fi

    # ── "cannot validate" != "invalid" ─────────────────────────────────────────
    # A restricted sandbox (or an offline host) can make `agy models` return an
    # empty catalog. Treating that like a bad pin turned OCTOPUS_AGY_MODEL resolution
    # into a spawn-time abort even when the pin was valid. Validation must fail OPEN
    # when the catalog is unreachable (agy still rejects a genuinely bad model at
    # dispatch), and only fail closed under an explicit strict opt-in.
    STUB_EMPTY="$TEST_TMP_DIR/bin-empty"
    mkdir -p "$STUB_EMPTY"
    cat > "$STUB_EMPTY/agy" <<'MOCK_AGY_EMPTY'
#!/usr/bin/env bash
# Offline/sandboxed: `agy models` yields no catalog.
[[ "${1:-}" == "models" ]] && exit 0
exit 0
MOCK_AGY_EMPTY
    chmod 755 "$STUB_EMPTY/agy"

    test_case "agy pin fails open when the catalog is unreachable (sandboxed/offline)"
    if printf 'payload' | env "PATH=$STUB_EMPTY:$PATH" bash -c '
    log() { :; }
    source "'"$PROJECT_ROOT"'/scripts/lib/model-resolver.sh" 2>/dev/null
    validate_agy_model_name "Gemini 3.5 Flash (Low)"
' 2>/dev/null; then
        test_pass
    else
        test_fail "unreachable catalog hard-failed validation instead of failing open"
    fi

    test_case "OCTOPUS_AGY_MODEL_STRICT=1 restores fail-closed on an unreachable catalog"
    if printf 'payload' | env "PATH=$STUB_EMPTY:$PATH" "OCTOPUS_AGY_MODEL_STRICT=1" bash -c '
    log() { :; }
    source "'"$PROJECT_ROOT"'/scripts/lib/model-resolver.sh" 2>/dev/null
    validate_agy_model_name "Gemini 3.5 Flash (Low)"
' 2>/dev/null; then
        test_fail "strict mode accepted a pin it could not validate"
    else
        test_pass
    fi

    # ── council diversity short-circuit ────────────────────────────────────────
    pick_provider() {
        local roster_json="$1" preferred="$2"
        bash -c '
        log() { :; }
        source "'"$PROJECT_ROOT"'/scripts/lib/council.sh" 2>/dev/null
        COUNCIL_ROSTER_JSON="$1"
        COUNCIL_PROVIDER_STATUS_JSON="{\"claude\":\"host-native\",\"opencode\":\"available\"}"
        COUNCIL_PROVIDERS="claude,opencode"
        council_pick_provider "$2"
    ' _ "$roster_json" "$preferred"
    }

    test_case "preferred provider passed over when its model family already holds a seat"
    out=$(pick_provider '[{"persona":"strategy-analyst","provider":"claude","provider_org":"anthropic"}]' claude)
    if [[ "$out" == "opencode" ]]; then
        test_pass
    else
        test_fail "expected opencode (anthropic model family already seated), got '$out'"
    fi

    test_case "preferred provider kept when its model family is not yet seated"
    out=$(pick_provider '[]' claude)
    if [[ "$out" == "claude" ]]; then
        test_pass
    else
        test_fail "expected claude on empty roster, got '$out'"
    fi

    test_case "falls back to an available provider when every model family is already seated"
    out=$(bash -c '
    log() { :; }
    source "'"$PROJECT_ROOT"'/scripts/lib/council.sh" 2>/dev/null
    COUNCIL_ROSTER_JSON="[{\"persona\":\"a\",\"provider\":\"claude\",\"provider_org\":\"anthropic\"},{\"persona\":\"b\",\"provider\":\"opencode\",\"provider_org\":\"opencode\"}]"
    COUNCIL_PROVIDER_STATUS_JSON="{\"claude\":\"host-native\",\"opencode\":\"available\"}"
    COUNCIL_PROVIDERS="claude,opencode"
    council_pick_provider claude
')
    if [[ "$out" == "claude" || "$out" == "opencode" ]]; then
        test_pass
    else
        test_fail "expected an available provider from the any-available fallback, got '$out'"
    fi

    # ── roster model lineage (issue #599 problem 3) ────────────────────────────
    # council_roster_entry_json recorded council_persona_model (the persona's
    # configured pin) even when seating placed the persona on a different
    # provider, so summary.json/config.json could label a seat with a model it
    # never ran — and benchmark_signal/score were computed against that wrong
    # model. Post-fix the entry records the same resolution dispatch uses
    # (get_agent_model provider/council/persona), with the persona pin kept only
    # as the fallback when the resolver isn't loaded. The stubs isolate the
    # behavior from the repo's live agents/config.yaml and providers.json.
    # The resolver stub records its received arguments to a file (the stub runs in
    # the bash -c subshell, so a variable would not survive back to this shell) —
    # letting the call-site's argument order/values be asserted, not just the
    # return-value plumbing.
    GET_AGENT_MODEL_ARGS_FILE="$TEST_TMP_DIR/get-agent-model-args.txt"
    roster_entry_model() {
        local persona="$1" provider="$2" mode="$3"
        bash -c '
        log() { :; }
        source "'"$PROJECT_ROOT"'/scripts/lib/council.sh" 2>/dev/null
        COUNCIL_ROSTER_JSON="[]"
        council_agent_config_value() {
            [[ "$2" == "model" ]] && echo "persona-pinned-model"
            return 0
        }
        case "$3" in
            *resolver-empty*) get_agent_model() { return 1; } ;;
            *resolver*) get_agent_model() {
                printf "%s|%s|%s\n" "$1" "$2" "$3" > "'"$GET_AGENT_MODEL_ARGS_FILE"'"
                echo "dispatch-resolved-model"
            } ;;
        esac
        case "$3" in
            *agy*) agy_current_model() { echo "agy-actual-model"; } ;;
        esac
        council_roster_entry_json "$1" "$2" | jq -r .model
    ' _ "$persona" "$provider" "$mode"
    }

    test_case "seat records the dispatch-resolved model, not the persona pin"
    rm -f "$GET_AGENT_MODEL_ARGS_FILE"
    out=$(roster_entry_model security-auditor opencode resolver)
    if [[ "$out" == "dispatch-resolved-model" ]]; then
        test_pass
    else
        test_fail "roster recorded '$out' — persona pin leaked into the seat artifact (lineage regressed)"
    fi

    test_case "resolver is called with the seated provider, the council phase, and the persona as role"
    # Pins the call-site contract: get_agent_model(provider, "council", persona) —
    # the same tuple run_agent_sync resolves with, which is the symmetry the fix
    # claims. An argument-order regression would silently resolve the wrong model.
    if [[ "$(cat "$GET_AGENT_MODEL_ARGS_FILE" 2>/dev/null)" == "opencode|council|security-auditor" ]]; then
        test_pass
    else
        test_fail "expected opencode|council|security-auditor, got '$(cat "$GET_AGENT_MODEL_ARGS_FILE" 2>/dev/null)'"
    fi

    test_case "persona pin remains the fallback when the dispatch resolver is not loaded"
    out=$(roster_entry_model security-auditor opencode plain)
    if [[ "$out" == "persona-pinned-model" ]]; then
        test_pass
    else
        test_fail "expected persona-pinned-model without a resolver, got '$out'"
    fi

    test_case "persona pin is used when the loaded resolver fails or returns empty"
    out=$(roster_entry_model security-auditor opencode resolver-empty)
    if [[ "$out" == "persona-pinned-model" ]]; then
        test_pass
    else
        test_fail "expected persona-pinned-model when resolver returns non-zero/empty, got '$out'"
    fi

    test_case "agy seat still records agy_current_model, not the generic resolver"
    out=$(roster_entry_model backend-architect agy "resolver agy")
    if [[ "$out" == "agy-actual-model" ]]; then
        test_pass
    else
        test_fail "expected agy-actual-model (agy carve-out), got '$out'"
    fi

    test_summary
}

council_role_names_cases() {
    test_suite "Council role namespacing"

    log() { :; }
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    source "$PROJECT_ROOT/scripts/lib/review.sh"

    test_case "design council roles keep legacy persona semantics"
    if [[ "$(octo_persona_role design-feasibility-reviewer)" == implementer ]] && \
       [[ "$(octo_persona_role design-research-reviewer)" == researcher ]] && \
       [[ "$(octo_persona_role design-code-reviewer)" == code-reviewer ]] && \
       [[ "$(octo_persona_role design-synthesizer)" == synthesizer ]]; then
        test_pass
    else
        test_fail "design council persona aliases changed behavior"
    fi

    test_case "implementation council roles keep legacy persona semantics"
    if [[ "$(octo_persona_role implementation-logic-reviewer)" == logic-reviewer ]] && \
       [[ "$(octo_persona_role implementation-security-reviewer)" == security-reviewer ]] && \
       [[ "$(octo_persona_role implementation-architecture-reviewer)" == arch-reviewer ]] && \
       [[ "$(octo_persona_role implementation-cve-reviewer)" == cve-reviewer ]] && \
       [[ "$(octo_persona_role implementation-diversity-reviewer)" == reviewer ]] && \
       [[ "$(octo_persona_role implementation-verifier)" == code-reviewer ]] && \
       [[ "$(octo_persona_role implementation-debater)" == code-reviewer ]] && \
       [[ "$(octo_persona_role implementation-synthesizer)" == code-reviewer ]]; then
        test_pass
    else
        test_fail "implementation council persona aliases changed behavior"
    fi

    test_case "implementation review fleet uses namespaced roles"
    review_file="$PROJECT_ROOT/scripts/lib/review.sh"
    if grep -Fq ':implementation-logic-reviewer:' "$review_file" && \
       grep -Fq ':implementation-security-reviewer:' "$review_file" && \
       grep -Fq ':implementation-architecture-reviewer:' "$review_file" && \
       grep -Fq ':implementation-cve-reviewer:' "$review_file" && \
       grep -Fq ':implementation-diversity-reviewer:' "$review_file" && \
       grep -Fq '"implementation-verifier" "review"' "$review_file" && \
       grep -Fq '"implementation-debater" "review"' "$review_file" && \
       grep -Fq '"implementation-synthesizer" "review"' "$review_file"; then
        test_pass
    else
        test_fail "implementation review still reuses execution-role names"
    fi


    test_case "Round 1 finding events preserve namespaced council role"
    review_file="$PROJECT_ROOT/scripts/lib/review.sh"
    if grep -Fq 'get_agent_model "$atype" "review" "${round1_roles[$idx]}"' "$review_file" && \
       grep -Fq 'role="${round1_roles[$idx]}" severity=' "$review_file"; then
        test_pass
    else
        test_fail "Round 1 finding event still collapses role to generic reviewer"
    fi

    test_case "suffixed OpenAI-compatible participants stay in the configured review fleet"
    fleet_home="$TEST_TMP_DIR/openai-compatible-agent-prefix"
    mkdir -p "$fleet_home/.claude-octopus/config"
    cat > "$fleet_home/.claude-octopus/config/providers.json" <<'EOF'
{
  "routing": {
    "features": {
      "review": ["openai-compatible-agent-custom"]
    }
  }
}
EOF
    configured_fleet="$(HOME="$fleet_home" _review_fleet_from_config)"
    if grep -Fq 'openai-compatible-agent-custom:implementation-logic-reviewer:' <<< "$configured_fleet"; then
        test_pass
    else
        test_fail "suffixed OpenAI-compatible participant was dropped: $configured_fleet"
    fi

    test_summary
}

provider_neutral_council_cases() {
    test_suite "Provider-neutral review council with role-based model routing"

    TMP_HOME="$TEST_TMP_DIR/provider-neutral-council"
    CHECKER="$TMP_HOME/check-providers.sh"
    mkdir -p "$TMP_HOME/.claude-octopus/config"
    cat >"$CHECKER" <<'EOF'
#!/bin/sh
cat <<'STATUS'
PROVIDER_CHECK_START
codex:available
commandcode:available
agy:missing
perplexity:missing
openrouter:missing
PROVIDER_CHECK_END
STATUS
EOF
    chmod +x "$CHECKER"
    cat >"$TMP_HOME/.claude-octopus/config/providers.json" <<'EOF'
{
  "version":"3.0",
  "providers": {
    "codex": {"default":"gpt-5.6-sol"},
    "commandcode": {
      "default":"deepseek/deepseek-v4-flash",
      "roles":{"architecture-reviewer":"minimaxai/minimax-m3"}
    },
    "claude": {"default":"claude-sonnet-5"}
  },
  "routing":{"phases":{},"roles":{}},
  "tiers":{},
  "overrides":{}
}
EOF

    export HOME="$TMP_HOME"
    export OCTOPUS_PROVIDER_CHECKER="$CHECKER"
    export OCTOPUS_ALLOWED_PROVIDERS="codex commandcode claude"

    output="$(bash "$PROJECT_ROOT/scripts/helpers/build-fleet.sh" review standard test 2>/dev/null)"
    provider_ids="$(printf '%s\n' "$output" | cut -d'|' -f1)"

    test_case "review council uses admitted council-capable providers without AGY/Perplexity"
    case "$provider_ids" in
      *$'\nagy'$'\n'*|agy$'\n'*|*$'\nperplexity'$'\n'*|perplexity$'\n'*)
        test_fail "unusable provider entered council: $output"
        ;;
      *)
        case $'\n'"$provider_ids"$'\n' in
          *$'\ncommandcode\n'*) test_pass ;;
          *) test_fail "CommandCode did not naturally fill a council seat: $output" ;;
        esac
        ;;
    esac

    test_case "review fleet inspection emits all eight effective seats in deterministic order"
    seat_count="$(printf '%s\n' "$provider_ids" | sed '/^$/d' | wc -l | tr -d ' ')"
    expected_provider_ids="$(printf '%s\n' claude-sonnet codex commandcode claude-sonnet codex codex codex claude-sonnet)"
    if [[ "$seat_count" != "8" ]]; then
      test_fail "expected eight review seats, got $seat_count: $output"
    elif [[ "$provider_ids" != "$expected_provider_ids" ]]; then
      test_fail "unexpected effective provider order: [$(printf '%s' "$provider_ids" | paste -sd, -)]"
    else
      test_pass
    fi

    test_case "invalid council provider policy fails closed"
    if OCTOPUS_COUNCIL_DEFAULT_PROVIDERS="codex,codex" bash "$PROJECT_ROOT/scripts/helpers/build-fleet.sh" review standard test >/dev/null 2>&1; then
      test_fail "duplicate council provider policy unexpectedly succeeded"
    else
      test_pass
    fi

    test_case "review seats remain role labels rather than provider identities"
    labels="$(echo "$output" | cut -d'|' -f2 | tr '\n' '|')"
    case "$labels" in
      *"Logic Reviewer"*"Security Reviewer"*"Architecture Reviewer"*"CVE Reviewer"*"Diversity Reviewer"*"Verifier"*"Debater"*"Synthesizer"*) test_pass ;;
      *) test_fail "review role labels changed: $labels" ;;
    esac

    test_case "provider-local role model resolves without changing provider identity"
    log() { :; }
    export PLUGIN_DIR="$PROJECT_ROOT"
    export OCTOPUS_PLATFORM=Linux
    source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    model="$(resolve_octopus_model commandcode commandcode review architecture-reviewer)"
    if [[ "$model" == "minimaxai/minimax-m3" ]]; then
      test_pass
    else
      test_fail "expected provider-local MiniMax role model, got '$model'"
    fi

    test_case "provider-local role model does not become a provider route"
    source "$PROJECT_ROOT/scripts/lib/execution-profile.sh"
    provider="$(octopus_execution_profile_provider review review architecture-reviewer commandcode)"
    if [[ "$provider" == "commandcode" ]]; then
      test_pass
    else
      test_fail "provider-local role model changed provider selection to '$provider'"
    fi

    test_summary
}

qwen_council_provider_cases() {
    # Tests that Qwen is a seatable council provider org:
    #   - present in the council auto/allowed provider lists
    #   - representable by a persona so council diversity/scoring can seat it



    test_suite "Qwen council provider"

    COUNCIL="$PROJECT_ROOT/scripts/lib/council.sh"
    CONFIG="$PROJECT_ROOT/agents/config.yaml"
    USAGE="$PROJECT_ROOT/scripts/lib/usage-help.sh"

    test_qwen_in_auto_list() {
        test_case "council auto provider list includes qwen"

        # shellcheck disable=SC1090
        if ( source "$COUNCIL" && [[ ",$COUNCIL_DEFAULT_PROVIDERS," == *",qwen,"* ]] ); then
            test_pass
        else
            test_fail "Council default provider policy should include qwen"
        fi
    }

    test_qwen_no_stale_list() {
        test_case "no stale qwen-less provider list remains in council.sh"

        if grep -q 'claude,codex,gemini,opencode,openrouter' "$COUNCIL"; then
            test_fail "council.sh still contains a provider list without qwen"
        else
            test_pass
        fi
    }

    test_qwen_validates() {
        test_case "council_validate_provider_list accepts an explicit qwen request"

        # council.sh is source-safe (function definitions only); validate is pure.
        # shellcheck disable=SC1090
        if ( source "$COUNCIL" && council_validate_provider_list "claude,codex,qwen" >/dev/null 2>&1 ); then
            test_pass
        else
            test_fail "--providers claude,codex,qwen should be accepted"
        fi
    }

    test_qwen_persona_seat() {
        test_case "config.yaml gives the qwen org a council persona with codex fallback"

        local block
        block="$(awk '/^  python-pro:/{f=1} f{print} f&&/^  [a-z].*:/&&!/^  python-pro:/{exit}' "$CONFIG")"
        if [[ "$block" == *"cli: qwen"* ]] && [[ "$block" == *"fallback_cli: codex"* ]]; then
            test_pass
        else
            test_fail "a persona should default to cli: qwen with fallback_cli: codex"
        fi
    }

    test_qwen_usage_doc() {
        test_case "usage help lists qwen as a --providers option"

        local rendered
        rendered=$(bash -c 'source "'$USAGE'"; usage_command council' 2>/dev/null || true)
        if [[ "$rendered" == *"qwen"* ]]; then
            test_pass
        else
            test_fail "rendered Council usage should document qwen"
        fi
    }

    test_qwen_syntax() {
        test_case "council.sh and usage-help.sh remain valid bash"

        if bash -n "$COUNCIL" && bash -n "$USAGE"; then
            test_pass
        else
            test_fail "edited scripts have syntax errors"
        fi
    }

    test_qwen_dispatch_model_flag() {
        test_case "qwen defers to its CLI only when no model is pinned or required"

        if (
            export TMPDIR="$TEST_TMP_DIR/qwen-dispatch-cache"
            export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/no-dispatch-config.json"
            unset OCTOPUS_QWEN_MODEL OCTOPUS_QWEN_ALLOWED_MODELS
            source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
            source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
            log() { :; }
            qwen_auth_method() { printf '%s\n' none; }

            local default_cmd pinned_cmd restricted_cmd literal_cmd env_cmd saved_cmd
            default_cmd=$(get_agent_command qwen review code-reviewer) || exit 1
            pinned_cmd=$(OCTOPUS_QWEN_MODEL=qwen3-coder-plus get_agent_command qwen review code-reviewer) || exit 1
            restricted_cmd=$(OCTOPUS_QWEN_ALLOWED_MODELS=qwen3-coder-plus get_agent_command qwen review code-reviewer) || exit 1
            literal_cmd=$(get_agent_command qwen:default review code-reviewer) || exit 1
            env_cmd=$(OCTOPUS_QWEN_MODEL=default get_agent_command qwen-research review code-reviewer) || exit 1
            printf '%s\n' '{"providers":{"qwen":{"default":"default"}}}' > "$OCTOPUS_PROVIDERS_CONFIG" || exit 1
            saved_cmd=$(get_agent_command qwen review code-reviewer) || exit 1

            [[ "$default_cmd" == *"qwen -o text"* && "$default_cmd" != *" -m "* &&
               "$pinned_cmd" == *" -m qwen3-coder-plus"* &&
               "$restricted_cmd" == *" -m qwen3-coder-plus"* &&
               "$literal_cmd" == *" -m default "* &&
               "$env_cmd" == *" -m default "* &&
               "$saved_cmd" == *" -m default "* ]]
        ); then
            test_pass
        else
            test_fail "Qwen delegated model selection or lost an explicit model when dispatch needed a model ID"
        fi
    }

    test_qwen_resolver_default() {
        test_case "qwen ignores the previous default cached in memory or on disk and keeps user pins"

        if (
            export TMPDIR="$TEST_TMP_DIR/qwen-cache"
            export CLAUDE_CODE_SESSION="qwen-upgrade"
            export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json"
            export OCTOPUS_COST_MODE=standard OCTOPUS_ROUTING_POLICY=off OCTOPUS_TASK_CLASS=none
            export OCTOPUS_MODEL_READ_ONLY=false
            unset OCTOPUS_QWEN_MODEL
            source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
            log() { :; }

            local legacy_key="MC_V2_qwen_A_qwen_P__R__M_standard_RP_off_TC_none_C_no_config"
            local previous_key="MC_V3_qwen_A_qwen_P__R__M_standard_RP_off_TC_none_C_no_config"
            local cached_var="_OCTO_MODEL_CACHE_${legacy_key}" cache_file resolved
            cache_file=$(octo_model_cache_file) || exit 1

            printf -v "$cached_var" '%s' qwen3-coder
            resolved=$(resolve_octopus_model qwen qwen) && [[ -z "$resolved" ]] || exit 1
            unset "$cached_var"

            jq -n --arg legacy "$legacy_key" --arg previous "$previous_key" \
                '{($legacy): "qwen3-coder", ($previous): "default"}' > "$cache_file" || exit 1
            resolved=$(resolve_octopus_model qwen qwen) && [[ -z "$resolved" ]] || exit 1
            [[ "$(OCTOPUS_QWEN_MODEL=qwen3-coder resolve_octopus_model qwen qwen)" == qwen3-coder ]]
        ); then
            test_pass
        else
            test_fail "Qwen ignored the configured CLI default or a model pin"
        fi
    }

    test_unpinned_qwen_dispatch_plan() {
        test_case "unpinned Qwen reaches the shared dispatch plan without a model flag"
        if (
            export OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/no-plan-config.json"
            export OCTOPUS_MODEL_READ_ONLY=true
            unset OCTOPUS_QWEN_MODEL OCTOPUS_QWEN_ALLOWED_MODELS
            source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
            source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
            source "$PROJECT_ROOT/scripts/lib/dispatch-plan.sh"
            log() { :; }
            qwen_auth_method() { printf '%s\n' none; }
            get_tool_policy() { printf '%s\n' read_exec; }
            PLUGIN_DIR="$PROJECT_ROOT"

            local seat cmd model argv plan
            for seat in qwen qwen-research; do
                model=$(get_agent_model "$seat" review code-reviewer) || exit 1
                cmd=$(get_agent_command "$seat" review code-reviewer) || exit 1
                argv=$(octo_dispatch_command_argv_json "$cmd") || exit 1
                plan=$(octo_dispatch_plan_create "$seat" review code-reviewer "$argv" "$model" 0 1 true) || exit 1
                jq -e '.provider == "qwen" and .selection_source == "provider-default"
                and .requested_model == "" and .canonical_model == "" and .model_family == "unknown"
                and (.argv | index("-m") == null and .[-2:] == ["-p", ""])' <<< "$plan" >/dev/null || exit 1
            done

            ! octo_dispatch_plan_create qwen:default review code-reviewer "$argv" "" 0 1 true &&
            ! octo_dispatch_plan_create codex review code-reviewer "$argv" "" 0 1 true &&
            ! octo_dispatch_plan_create qwen review code-reviewer '["qwen","-m","default"]' "" 0 1 true &&
            ! OCTOPUS_QWEN_ALLOWED_MODELS=default octo_dispatch_plan_create qwen review code-reviewer "$argv" "" 0 1 true
        ); then
            test_pass
        else
            test_fail "Qwen's delegated model did not survive dispatch planning"
        fi
    }

    test_qwen_in_auto_list
    test_qwen_dispatch_model_flag
    test_qwen_resolver_default
    test_unpinned_qwen_dispatch_plan
    test_qwen_no_stale_list
    test_qwen_validates
    test_qwen_persona_seat
    test_qwen_usage_doc
    test_qwen_syntax

    test_summary
}

run_isolated_test_groups --supervised \
    council_chair_fallback_cap_cases \
    council_claude_seat_cache_cases \
    council_host_self_dispatch_cases \
    council_model_selection_fixes_cases \
    council_role_names_cases \
    provider_neutral_council_cases \
    qwen_council_provider_cases
