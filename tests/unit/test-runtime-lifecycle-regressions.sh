#!/usr/bin/env bash
# Runtime and process-lifecycle regressions consolidated from historical suites:
#   #947 PID-wait window derivation (spawn_agent_capture_pid)
#   v8.30 continuation: resume_agent gates and Agent Teams bridge agent IDs
#   execution profile resolution (provider, model, reasoning level and policy)
#   v8.40 SubagentStop progress upserts, shared lock, and concurrent writers
#   v10 cancellation, stale-seat reconciliation, and safe retry attempts
# Hermetic: every fixture lives under TEST_TMP_DIR; no provider CLI is required.
# shellcheck disable=SC2034 # fixture globals are read by sourced and eval'd production functions
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
PLUGIN_DIR="$PROJECT_ROOT"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Runtime lifecycle regressions"

export HOME="$TEST_TMP_DIR/home"
export TMPDIR="$TEST_TMP_DIR/tmp"
mkdir -p "$HOME" "$TMPDIR"
PARENT_SENTINEL="$TEST_TMP_DIR/parent-sentinel"
printf 'parent fixture\n' > "$PARENT_SENTINEL"

tree_parent="" tree_child="" concurrent_pids=""
cleanup_tree() {
    [[ "$tree_parent" =~ ^[0-9]+$ ]] && kill -KILL "$tree_parent" 2>/dev/null || true
    [[ "$tree_child" =~ ^[0-9]+$ ]] && kill -KILL "$tree_child" 2>/dev/null || true
}
# atomic_json_update swaps and restores the caller's EXIT trap; a background
# writer subshell can then run it. Only the top-level shell may delete fixtures.
cleanup_runtime_suite() {
    [[ "${BASH_SUBSHELL:-0}" -eq 0 ]] || return 0
    trap '' INT TERM HUP
    cleanup_tree
    local job_pids=""
    job_pids="$(jobs -p 2>/dev/null || true)"
    if [[ -n "${concurrent_pids:-}${job_pids}" ]]; then
        local cpid
        for cpid in $concurrent_pids $job_pids; do
            kill -TERM -- "-$cpid" "$cpid" 2>/dev/null || true
        done
        for cpid in $concurrent_pids $job_pids; do
            kill -KILL -- "-$cpid" "$cpid" 2>/dev/null || true
        done
        for cpid in $concurrent_pids $job_pids; do
            wait "$cpid" 2>/dev/null || true
        done
        concurrent_pids=""
    fi
    if [[ -n "${sleep_pid_file:-}" && -s "$sleep_pid_file" ]]; then
        kill -KILL "$(cat "$sleep_pid_file")" 2>/dev/null || true
    fi
    cleanup_test_environment
}
trap cleanup_runtime_suite EXIT
trap 'cleanup_runtime_suite; trap - EXIT INT; kill -INT $$' INT
trap 'cleanup_runtime_suite; trap - EXIT TERM; kill -TERM $$' TERM
trap 'cleanup_runtime_suite; trap - EXIT HUP; kill -HUP $$' HUP

# ════════════════════════════════════════════════════════════════════════════
# #947: spawn_agent_capture_pid's PID-wait window must follow the summarizer
# preflight chain's real per-candidate timeout, including OCTOPUS_AGENT_TIMEOUT.
# ════════════════════════════════════════════════════════════════════════════
# Load only the helpers under test so the fixture controls spawn_agent,
# compute_dynamic_timeout, and log.
eval "$(sed -n '/^_octopus_prune_task_id_reservations() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")"
eval "$(sed -n '/^_octopus_next_spawn_task_id() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")"
eval "$(sed -n '/^_octopus_spawn_summarizer_candidate_count() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")"
eval "$(sed -n '/^_octopus_spawn_pid_wait_default_attempts() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")"
eval "$(sed -n '/^spawn_agent_capture_pid() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")"

export WORKSPACE_DIR="$TEST_TMP_DIR"
log() { :; }

# ── static guards: the exact buggy fixed-window shape must be gone ──────────

test_case "PID-wait window is no longer a bare hardcoded 1200 default"
if grep -q 'OCTOPUS_SPAWN_PID_WAIT_ATTEMPTS:-1200' "$PROJECT_ROOT/scripts/lib/spawn.sh"; then
    test_fail "spawn.sh still hardcodes the fixed 120s (1200-attempt) window that #947 outran"
else
    test_pass
fi

test_case "spawn_agent_capture_pid derives its default window via the named helper"
if grep -q '_octopus_spawn_pid_wait_default_attempts' "$PROJECT_ROOT/scripts/lib/spawn.sh"; then
    test_pass
else
    test_fail "expected spawn_agent_capture_pid to derive its default window via a named helper"
fi

# ── pure formula tests: no timing involved ───────────────────────────────────

test_case "falls back to a fixed 360s/candidate estimate when heartbeat.sh isn't sourced"
unset -f compute_dynamic_timeout 2>/dev/null || true
result=$(_octopus_spawn_pid_wait_default_attempts)
# (360s * 5 worst-case candidates + 60s margin) * 10 attempts/sec = 18600
if [[ "$result" == "18600" ]]; then
    test_pass
else
    test_fail "expected 18600 attempts (360s/candidate fallback), got: $result"
fi

test_case "scales with compute_dynamic_timeout's budget the same way OCTOPUS_AGENT_TIMEOUT does"
# This is the exact reported scenario: OCTOPUS_AGENT_TIMEOUT=900 makes
# compute_dynamic_timeout return 900 unconditionally (its env override is
# checked before task_type), regardless of what task_type spawn_agent_capture_pid
# would otherwise have guessed.
compute_dynamic_timeout() { echo 900; }
result=$(_octopus_spawn_pid_wait_default_attempts)
# (900 * 5 + 60) * 10 = 45600
if [[ "$result" == "45600" ]]; then
    test_pass
else
    test_fail "expected 45600 attempts for a 900s dynamic timeout, got: $result"
fi
unset -f compute_dynamic_timeout

test_case "derived window exceeds the old fixed 1200-attempt default once a single candidate alone would have outrun it"
# Regression scenario from the report: a "standard" dynamic timeout with the
# leak-safe boost (lib/heartbeat.sh: 120+60=180s) already exceeds the old
# fixed 120s window on the FIRST summarizer candidate alone.
compute_dynamic_timeout() { echo 180; }
result=$(_octopus_spawn_pid_wait_default_attempts)
if [[ "$result" -gt 1200 ]]; then
    test_pass
else
    test_fail "expected derived window > 1200 (old fixed default) for a 180s candidate budget, got: $result"
fi
unset -f compute_dynamic_timeout

test_case "never derives a window smaller than the historical 1200-attempt default"
compute_dynamic_timeout() { echo 0; }
result=$(_octopus_spawn_pid_wait_default_attempts)
if [[ "$result" == "1200" ]]; then
    test_pass
else
    test_fail "expected floor of 1200 attempts for a 0s dynamic timeout, got: $result"
fi
unset -f compute_dynamic_timeout

test_case "ignores a non-numeric compute_dynamic_timeout result instead of breaking arithmetic"
compute_dynamic_timeout() { echo "not-a-number"; }
result=$(_octopus_spawn_pid_wait_default_attempts)
if [[ "$result" == "18600" ]]; then
    test_pass
else
    test_fail "expected the 360s/candidate fallback for a non-numeric result, got: $result"
fi
unset -f compute_dynamic_timeout

test_case "treats a leading-zero OCTOPUS_AGENT_TIMEOUT override as decimal, not octal"
# compute_dynamic_timeout echoes OCTOPUS_AGENT_TIMEOUT back verbatim when it's
# set (lib/heartbeat.sh), so a zero-padded override like "0900" reaches this
# function unmodified. Bash arithmetic treats a leading 0 as an octal prefix;
# "0900" contains an invalid octal digit (9) and would abort the arithmetic
# entirely without the 10# base-10 forcing, silently collapsing the derived
# window back down to the 1200-attempt floor it exists to move past.
compute_dynamic_timeout() { echo "0900"; }
result=$(_octopus_spawn_pid_wait_default_attempts)
if [[ "$result" == "45600" ]]; then
    test_pass
else
    test_fail "expected 45600 attempts (decimal 900s/candidate), got: $result"
fi
unset -f compute_dynamic_timeout

test_case "treats a leading-zero value with only valid-octal digits as decimal, not octal"
# A subtler variant of the above: "0600" is syntactically valid octal (all
# digits 0-6), so this one wouldn't error, it would silently compute the
# WRONG (smaller) window instead of failing loudly. Octal 0600 = decimal 384;
# if this regresses to plain arithmetic, attempts would come out as (384*5+60)*10
# = 19800 instead of the correct decimal (600*5+60)*10 = 30600.
compute_dynamic_timeout() { echo "0600"; }
result=$(_octopus_spawn_pid_wait_default_attempts)
if [[ "$result" == "30600" ]]; then
    test_pass
else
    test_fail "expected 30600 attempts (decimal 600s/candidate), got: $result (octal misparse gives 19800)"
fi
unset -f compute_dynamic_timeout

# ── end-to-end wiring: spawn_agent_capture_pid actually uses the derived
# default (not just computing and discarding it), exercised at a small, fast
# timescale so the suite stays quick ──────────────────────────────────────

test_case "an explicit OCTOPUS_SPAWN_PID_WAIT_ATTEMPTS override still takes priority over the derived default"
compute_dynamic_timeout() { echo 900; }  # would derive a huge default if it were consulted
spawn_agent() { sleep 0.2; printf '%s\n' 555555; }
export "OCTOPUS_SPAWN_PID_WAIT_ATTEMPTS=20"
pid=$(spawn_agent_capture_pid codex prompt override-task implementer tangle) || true
unset OCTOPUS_SPAWN_PID_WAIT_ATTEMPTS
unset -f compute_dynamic_timeout
if [[ "$pid" == "555555" ]]; then
    test_pass
else
    test_fail "expected explicit override to still take priority, got: ${pid:-empty}"
fi

test_case "spawn_agent_capture_pid actually uses the derived default window, not just OCTOPUS_SPAWN_PID_WAIT_ATTEMPTS"
# No explicit OCTOPUS_SPAWN_PID_WAIT_ATTEMPTS override here: this must fail
# if spawn_agent_capture_pid ignores the derived value and keeps the old
# hardcoded 1200-attempt/120s default. A prior version of this test stubbed
# compute_dynamic_timeout to 6s, which derives (6*5+60)*10 = 900 attempts,
# below the 1200 floor, so it silently floors back UP to 1200, the exact old
# default. That made the test pass identically whether or not the derived
# value was ever consulted.
#
# A second version tried to prove the >1200 cap by having spawn_agent race a
# shared counter file against the outer loop (spawn_agent polling for a
# threshold tick count while the loop's shadowed `awk` wrote to the same
# file). That passed on Linux CI but failed on macOS CI (0s, empty pid),
# two independently forked processes polling one file for a threshold is
# exactly the kind of cross-platform timing race this rewrite avoids.
#
# This version has no second process and no threshold race at all: the
# loop's own `sleep 0.1` (called exactly once per iteration, immediately
# before `((attempts++))`) is shadowed to a no-op that just ticks a counter
# file instead of waiting, so the loop spins to its true conclusion almost
# instantly. `spawn_agent` is a single background process that outlives that
# entire spin (a real, generously long sleep) and never writes a PID, so the
# loop is guaranteed to run until `attempts` naturally reaches `max_attempts`
# rather than exiting early via the pid-found or wrapper-died branches. The
# number of ticks left behind is then an exact, deterministic record of
# max_attempts: 1250 if the derived value from a 13s dynamic timeout was
# used, 1200 if the code regressed to the old hardcoded default.
unset OCTOPUS_SPAWN_PID_WAIT_ATTEMPTS 2>/dev/null || true
compute_dynamic_timeout() { echo 13; }   # derives (13*5+60)*10 = 1250 attempts, just above the old 1200 default
tick_file=$(mktemp "$TEST_TMP_DIR/sleep-ticks.XXXXXX")
: >"$tick_file"
sleep_pid_file=$(mktemp "$TEST_TMP_DIR/agent-sleep-pid.XXXXXX")
sleep() { printf 'x' >>"$tick_file"; }   # no real delay; each call just ticks the counter
spawn_agent() {
    # Outlives the loop's spin; never writes a PID. This is a ceiling, not a
    # target: the test's own runtime is bounded by how long the loop's 1250
    # iterations actually take (awk+kill overhead per iteration, a few
    # seconds locally, but CI runners vary), and spawn_agent_capture_pid
    # kills this early via the reaping below the moment the loop finishes.
    # It only needs to outlast whatever that takes; a short duration risks
    # the loop being cut off mid-spin on a slower runner, undercounting
    # tick_count and failing the assertion below for a reason that has
    # nothing to do with the code under test, so it errs generously long
    # rather than being tuned tightly to an environment-dependent number.
    #
    # `command sleep` (not `wait`ed on by spawn_agent_capture_pid's own
    # error-path kill, which only reaches this function's own wrapper PID,
    # not its child) would otherwise leak a real orphaned sleep process for
    # the rest of its duration once the loop gives up, backgrounding it
    # here and recording its own PID lets the test reap it explicitly below
    # instead.
    (exec sleep 600) &
    echo $! >"$sleep_pid_file"
    wait
}
pid=$(spawn_agent_capture_pid codex prompt counted-task implementer tangle 2>/dev/null) || true
unset -f compute_dynamic_timeout sleep spawn_agent
tick_count=$(wc -c <"$tick_file" 2>/dev/null || echo 0)
if [[ -f "$sleep_pid_file" ]]; then
    kill "$(cat "$sleep_pid_file")" 2>/dev/null || true
fi
rm -f "$tick_file" "$sleep_pid_file"
if [[ -z "$pid" && "$tick_count" -eq 1250 ]]; then
    test_pass
else
    test_fail "expected an empty pid and exactly 1250 polling attempts (the derived window; 1200 would mean the old hardcoded default is still in effect), got pid='${pid:-empty}' tick_count=$tick_count"
fi

test_case "preflight_candidates follows dispatch.sh's configured summarizer source"
# The dispatch library owns candidate admission, deduplication, and ordering.
# When it is present, spawn.sh must use that same source instead of reviving a
# removed provider cascade or silently keeping a stale fixed count.
octo_summarizer_candidates() {
    printf '%s\n' commandcode codex:gpt-mini claude-sonnet
}
result=$(_octopus_spawn_pid_wait_default_attempts)
if [[ "$result" == "11400" ]]; then
    test_pass
else
    test_fail "expected 11400 attempts (360s * 3 configured candidates + 60s margin), got: $result"
fi
unset -f octo_summarizer_candidates

test_case "fallback 360s/candidate estimate in spawn.sh stays in lockstep with heartbeat.sh's complex-case formula"
# #948 review: the 360s fallback used when heartbeat.sh isn't sourced (an
# optional dep of spawn.sh, e.g. a test harness loading only this file)
# approximates compute_dynamic_timeout's worst-case "complex" task-type
# formula: 300 + leak_safe_boost, boost=60. Nothing ties the two files
# together the way the lockstep test above does for preflight_candidates,
# if heartbeat.sh's constants change, this fallback silently goes stale
# with no failing test to flag it.
heartbeat_complex_base=$(grep -F -A1 'full|premium|complex)' "$PROJECT_ROOT/scripts/lib/heartbeat.sh" | grep -o '[0-9]\+ + leak_safe_boost' | grep -o '^[0-9]\+') || heartbeat_complex_base=""
heartbeat_leak_safe_boost=$(grep -m1 'leak_safe_boost=60' "$PROJECT_ROOT/scripts/lib/heartbeat.sh" | grep -o '[0-9]\+') || heartbeat_leak_safe_boost=""
spawn_fallback_secs=$(grep -m1 'local preflight_secs=' "$PROJECT_ROOT/scripts/lib/spawn.sh" | grep -o '[0-9]\+') || spawn_fallback_secs=""
if [[ -n "$heartbeat_complex_base" && -n "$heartbeat_leak_safe_boost" ]]; then
    heartbeat_worst_case=$((heartbeat_complex_base + heartbeat_leak_safe_boost))
else
    heartbeat_worst_case=""
fi
if [[ -n "$heartbeat_worst_case" && -n "$spawn_fallback_secs" && "$spawn_fallback_secs" == "$heartbeat_worst_case" ]]; then
    test_pass
else
    test_fail "spawn.sh's 360s fallback (${spawn_fallback_secs:-not found}) no longer matches heartbeat.sh's worst-case complex-task formula (${heartbeat_worst_case:-not found}, from base=${heartbeat_complex_base:-not found} + boost=${heartbeat_leak_safe_boost:-not found}), update _octopus_spawn_pid_wait_default_attempts's fallback in scripts/lib/spawn.sh to match"
fi

# ════════════════════════════════════════════════════════════════════════════
# v8.30 continuation: resume_agent gates, instruction JSON, signal, and the
# Agent Teams bridge agent-ID ledger. Retry-path wiring (bridge lookup, resume
# before cold spawn) is exercised behaviorally in test-tangle-retry-feedback.sh.
# ════════════════════════════════════════════════════════════════════════════
run_resume_agent() {
    local workspace="$1" continuation="$2" agent_id="$3"
    (
        log() { :; }
        bridge_register_task() { printf '%s|%s|%s|%s\n' "$@" > "$workspace/bridge-register"; }
        eval "$(sed -n '/^resume_agent() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/agent-utils.sh")"
        unset -f octopus_agent_teams_can_honor_timeout 2>/dev/null || true
        WORKSPACE_DIR="$workspace" RESULTS_DIR="$workspace/results" TIMEOUT=0
        SUPPORTS_CONTINUATION="$continuation" SUPPORTS_STABLE_AGENT_TEAMS=true
        resume_agent "$agent_id" "retry prompt" "task-7" "implementer" "tangle"
    )
}

test_case "resume_agent refuses when continuation is unsupported or the agent ID is empty"
resume_ws="$TEST_TMP_DIR/resume"
mkdir -p "$resume_ws"
if ! run_resume_agent "$resume_ws" false agent-1 >/dev/null 2>&1 &&
   ! run_resume_agent "$resume_ws" true "" >/dev/null 2>&1 &&
   [[ ! -e "$resume_ws/agent-teams/task-7.json" ]]; then
    test_pass
else
    test_fail "resume_agent must return 1 without writing an instruction when gated"
fi

test_case "resume_agent writes a send_message instruction, registers the task, and emits AGENT_TEAMS_RESUME"
resume_out="$(run_resume_agent "$resume_ws" true agent-abc 2>/dev/null)" || resume_out="rc=$?"
if [[ "$resume_out" == "AGENT_TEAMS_RESUME:agent-abc:task-7:implementer:tangle" ]] &&
   jq -e '.dispatch_method == "send_message" and .agent_id == "agent-abc" and .task_id == "task-7"' \
       "$resume_ws/agent-teams/task-7.json" >/dev/null 2>&1 &&
   [[ "$(cat "$resume_ws/bridge-register" 2>/dev/null)" == "task-7|claude-resume|tangle|implementer" ]] &&
   grep -q 'Resumed Agent: agent-abc' "$resume_ws/results/claude-task-7.md"; then
    test_pass
else
    test_fail "resume contract incomplete: $resume_out"
fi

test_case "retry_failed_subtasks falls back to one cold dispatch when resume_agent fails"
failed_resume_dir="$TEST_TMP_DIR/failed-resume-fallback"
mkdir -p "$failed_resume_dir/results"
failed_resume_result="$failed_resume_dir/codex-tangle-42-2.md"
cat > "$failed_resume_result" <<'EOF_FAILED_RESUME'
# Agent: codex
# Task ID: tangle-42-2
# Role: implementer
# Prompt: Implement the failed seat
# Started: Mon Jun 29 13:41:36 WEST 2026

## Output
incomplete attempt

## Status: FAILED (Missing completion marker)
EOF_FAILED_RESUME
if (
    source "$PROJECT_ROOT/scripts/lib/agent-utils.sh"
    WORKSPACE_DIR="$failed_resume_dir"
    RESULTS_DIR="$failed_resume_dir/results"
    FAILED_SUBTASKS="result:${failed_resume_result}"$'\n'
    MAX_QUALITY_RETRIES=1
    SUPPORTS_CONTINUATION=true
    OCTOPUS_TANGLE_RETRY_SWITCH_PROVIDER=false
    log() { :; }
    is_provider_locked() { return 0; }
    search_similar_errors() { echo 0; }
    flag_repeat_error() { :; }
    should_use_agent_teams() { return 1; }
    bridge_get_agent_id() {
        printf '%s\n' "$1" >> "$failed_resume_dir/lookups.log"
        [[ "$1" == "tangle-42-2" ]] && printf '%s\n' "prev-agent-42"
    }
    resume_agent() {
        printf '%s|%s\n' "$1" "$3" >> "$failed_resume_dir/resume-attempts.log"
        return 1
    }
    spawn_agent_capture_pid() {
        printf '%s|%s|%s\n' "$1" "$3" "$4" >> "$failed_resume_dir/cold-dispatches.log"
        printf '%s\n' "99999"
        return 0
    }
    tangle_spawn_subtask() {
        printf '%s|%s|%s\n' "$1" "$3" "$4" >> "$failed_resume_dir/cold-dispatches.log"
        TANGLE_SPAWNED_PID="99999"
        return 0
    }
    tangle_wait_for_subtasks() { :; }
    octopus_tangle_cancel_active() { :; }
    _octopus_tangle_restore_traps() { :; }
    review_kill_process_tree_frozen() { :; }
    review_kill_descendants_frozen() { :; }
    retry_failed_subtasks "42" "1"
) &&
   [[ "$(wc -l < "$failed_resume_dir/resume-attempts.log" | tr -d '[:space:]')" == "1" ]] &&
   grep -Fxq 'prev-agent-42|tangle-42-retry1-2' "$failed_resume_dir/resume-attempts.log" &&
   [[ "$(wc -l < "$failed_resume_dir/cold-dispatches.log" | tr -d '[:space:]')" == "1" ]] &&
   grep -Fxq 'codex|tangle-42-retry1-2|implementer' "$failed_resume_dir/cold-dispatches.log"; then
    test_pass
else
    test_fail "failed resume did not fall back to exactly one cold dispatch"
fi

run_bridge() {
    local mode="$1"
    (
        log() { :; }
        OCTOPUS_AGENT_TEAMS_BRIDGE="$mode"
        SUPPORTS_AGENT_TEAMS_BRIDGE=true
        source "$PROJECT_ROOT/scripts/agent-teams-bridge.sh"
        # Override paths after sourcing; the library resets them to defaults.
        _BRIDGE_DIR="$TEST_TMP_DIR/bridge-$mode"
        _BRIDGE_LEDGER="$_BRIDGE_DIR/task-ledger.json"
        _BRIDGE_LOCKFILE="$_BRIDGE_DIR/.ledger.lock"
        mkdir -p "$_BRIDGE_DIR"
        echo '{"tasks": {}}' > "$_BRIDGE_LEDGER"
        bridge_store_agent_id "task-123" "agent-456" || echo "store-rc=$?"
        echo "known=$(bridge_get_agent_id "task-123" 2>/dev/null || true)"
        echo "unknown=$(bridge_get_agent_id "missing-task" 2>/dev/null || true)"
    )
}

test_case "bridge agent IDs round-trip and an unknown task resolves to empty"
if [[ "$(run_bridge enabled)" == $'known=agent-456\nunknown=' ]]; then
    test_pass
else
    test_fail "unexpected bridge output: $(run_bridge enabled)"
fi

test_case "a disabled bridge neither stores nor returns agent IDs"
if [[ "$(run_bridge disabled)" == $'known=\nunknown=' ]] &&
   jq -e '.tasks == {}' "$TEST_TMP_DIR/bridge-disabled/task-ledger.json" >/dev/null; then
    test_pass
else
    test_fail "disabled bridge leaked agent IDs"
fi

test_case "Agent Teams dispatch JSON carries agent_id and continuation registers a task map"
spawn_body="$(sed -n '/^spawn_agent() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/spawn.sh")"
if grep -q 'agent_id: ""' <<< "$spawn_body" &&
   grep -q '\.task-agent-map' <<< "$spawn_body" &&
   grep -q 'AGENT_TEAMS_RESUME' "$(resolve_claude_skill_path flow-develop)" &&
   grep -q 'bridge_store_agent_id' "$(resolve_claude_skill_path flow-develop)"; then
    test_pass
else
    test_fail "Agent Teams continuation handoff is missing from spawn_agent or flow-develop"
fi


# ════════════════════════════════════════════════════════════════════════════
# Execution profile: phase/role routing and reasoning resolution precedence.
# ════════════════════════════════════════════════════════════════════════════
profile_cfg="$TEST_TMP_DIR/execution-profile/providers.json"
mkdir -p "$(dirname "$profile_cfg")"
cat > "$profile_cfg" <<'JSON'
{
  "providers": {
    "codex": {"reasoning":"gpt-5.6-sol","reasoning_effort":"low","reasoning_policy":"best_effort"},
    "claude": {"reasoning_effort":"high","reasoning_policy":"strict"},
    "openai-compatible-agent": {"reasoning":{"default":"medium","policy":"strict"}},
    "openai-compatible": {"reasoning":{"default":"high","policy":"best_effort"},"reasoning_effort":"low","reasoning_policy":"strict"}
  },
  "routing": {
    "phases": {
      "research": {"provider":"gemini","model":"gemini-3.1-pro-preview","reasoning":"high","reasoningPolicy":"best_effort"}
    },
    "roles": {
      "implementer": {"provider":"openai-compatible-agent","model":"deepseek-ai/DeepSeek-V4-Pro","reasoning":"medium","reasoningPolicy":"strict"},
      "logic-reviewer": {"provider":"codex","model":"gpt-5.6","reasoning":"medium","reasoningPolicy":"strict"},
      "quick-checker": {"provider":"codex","model":"gpt-5.6-mini","reasoning":"low","reasoningPolicy":"strict"},
      "legacy-reviewer": "claude:sonnet"
    }
  }
}
JSON
source "$PROJECT_ROOT/scripts/lib/execution-profile.sh"
export OCTOPUS_PROVIDERS_CONFIG="$profile_cfg"
profile_eq() {
    local actual="$1" expected="$2" desc="$3"
    test_case "execution profile: $desc"
    if [[ "$actual" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected=[$expected] got=[$actual]"
    fi
}
profile_eq "$(octopus_profile_provider council logic-reviewer fallback)" codex "council role provider"
profile_eq "$(octopus_profile_model council logic-reviewer)" gpt-5.6 "council role model"
profile_eq "$(octopus_profile_provider council quick-checker fallback)" codex "second council role provider"
profile_eq "$(octopus_profile_model council quick-checker)" gpt-5.6-mini "second council role model"
profile_eq "$(octopus_resolve_reasoning_level codex council quick-checker)" low "role reasoning level"
profile_eq "$(octopus_profile_provider build implementer fallback)" openai-compatible-agent "build role provider"
profile_eq "$(octopus_profile_model build implementer)" deepseek-ai/DeepSeek-V4-Pro "build role model"
profile_eq "$(octopus_profile_provider review legacy-reviewer fallback)" claude "legacy provider:model string provider"
profile_eq "$(octopus_profile_model review legacy-reviewer)" sonnet "legacy provider:model string model"
profile_eq "$(octopus_profile_provider research unknown fallback)" gemini "phase provider for an unknown role"
profile_eq "$(octopus_profile_model research unknown)" gemini-3.1-pro-preview "phase model for an unknown role"
profile_eq "$(octopus_resolve_reasoning_level codex council logic-reviewer)" medium "role reasoning outranks provider default"
profile_eq "$(octopus_resolve_reasoning_policy codex council logic-reviewer)" strict "role reasoning policy"
profile_eq "$(octopus_resolve_reasoning_level codex "" "")" low "provider reasoning_effort beside the reasoning model slot"
profile_eq "$(octopus_resolve_reasoning_policy claude "" "")" strict "provider reasoning_policy"
profile_eq "$(octopus_resolve_reasoning_level openai-compatible-agent "" "")" medium "legacy provider reasoning object level"
profile_eq "$(octopus_resolve_reasoning_policy openai-compatible-agent "" "")" strict "legacy provider reasoning object policy"
profile_eq "$(octopus_resolve_reasoning_level openai-compatible "" "")" low "reasoning_effort outranks a legacy reasoning object"
profile_eq "$(octopus_resolve_reasoning_policy openai-compatible "" "")" strict "reasoning_policy outranks a legacy reasoning object"
profile_eq "$(octopus_reasoning_cli_fragment codex medium strict)" "-c model_reasoning_effort=\"medium\"" "codex reasoning flag"
profile_eq "$(octopus_reasoning_cli_fragment claude high strict)" "--effort high" "claude reasoning flag"
profile_eq "$(octopus_reasoning_cli_fragment openai-compatible-agent medium strict)" \
    "--reasoning-effort medium --reasoning-policy strict" "openai-compatible-agent reasoning flags"
profile_rc=0
octopus_reasoning_cli_fragment gemini high strict >/dev/null 2>&1 || profile_rc=$?
profile_eq "$profile_rc" 2 "strict reasoning is refused for a provider without a reasoning flag"
profile_eq "$(octopus_reasoning_cli_fragment gemini high best_effort)" "" "best-effort reasoning is dropped for a provider without a reasoning flag"
OCTOPUS_COUNCIL_LOGIC_REVIEWER_AGENT=codex:local-shell-override
profile_eq "$(octopus_explicit_provider_override council logic-reviewer)" codex:local-shell-override "unexported shell override remains visible"
unset OCTOPUS_COUNCIL_LOGIC_REVIEWER_AGENT
profile_eq "$(OCTOPUS_LOGIC_REVIEWER_REASONING=high octopus_resolve_reasoning_level codex council logic-reviewer)" high "role reasoning env override"
profile_eq "$(OCTOPUS_COUNCIL_LOGIC_REVIEWER_REASONING=low octopus_resolve_reasoning_level codex council logic-reviewer)" low "phase-qualified role reasoning env override"
unset OCTOPUS_PROVIDERS_CONFIG

# ════════════════════════════════════════════════════════════════════════════
# v8.40 SubagentStop progress capture: canonical task upsert, lock release,
# concurrent hook/shell writers, live-lock preservation, hard-aged reclaim.
# ════════════════════════════════════════════════════════════════════════════
HOOK="$PLUGIN_DIR/hooks/subagent-result-capture.sh"

test_case "SubagentStop records the subagent agent_type in the result file"
if grep -q 'Agent-Type' "$HOOK"; then
    test_pass
else
    test_fail "subagent-result-capture.sh no longer writes Agent-Type"
fi

test_case "SubagentStop completion upserts the matching progress task exactly once"
HOOK_WORKSPACE="$TEST_TMP_DIR/hook-workspace"
HOOK_RESULTS="$HOOK_WORKSPACE/results"
HOOK_TEAMS="$HOOK_WORKSPACE/agent-teams"
mkdir -p "$HOOK_RESULTS" "$HOOK_TEAMS"
HOOK_RESULT_FILE="$HOOK_RESULTS/claude-task-1.md"
cat > "$HOOK_TEAMS/task-1.json" <<EOF
{"dispatch_method":"agent_teams","result_file":"$HOOK_RESULT_FILE"}
EOF
cat > "$HOOK_WORKSPACE/progress.json" <<EOF
{"phase":"develop","total_agents":2,"completed_agents":1,"total_time_ms":0,"agents":[{"name":"claude","task_id":"task-1","phase":"develop","status":"running","started_at":"2026-08-11T00:00:00Z","elapsed_ms":0,"cost":0,"output_file":"$HOOK_RESULTS/../results/claude-task-1.md"},{"name":"legacy","task_id":"legacy-terminal","phase":"develop","status":"completed","started_at":"","elapsed_ms":null,"cost":null,"output_file":""}]}
EOF
HOOK_INPUT='{"last_assistant_message":"Implemented the requested change.","agent_id":"agent-1","agent_type":"claude"}'
printf '%s' "$HOOK_INPUT" | OCTOPUS_WORKSPACE="$HOOK_WORKSPACE" "$HOOK"
printf '%s' "$HOOK_INPUT" | OCTOPUS_WORKSPACE="$HOOK_WORKSPACE" "$HOOK"
if jq -e '
  .total_agents == 2 and
  .completed_agents == 2 and
  .successful_agents == 2 and
  (.total_time_ms | numbers) and
  (.total_cost | numbers) and
  (.agents | length) == 2 and
  .agents[0].task_id == "task-1" and
  .agents[0].status == "completed" and
  ([.agents[] | select(.status == "running")] | length) == 0
' "$HOOK_WORKSPACE/progress.json" >/dev/null; then
  test_pass
else
  test_fail "hook failed canonical-path matching, numeric coercion, or idempotent counting"
fi

test_case "SubagentStop releases the shared lock for later shell progress updates"
if [[ ! -e "$HOOK_WORKSPACE/progress.json.lock" ]] && (
  source "$PLUGIN_DIR/scripts/lib/validation.sh"
  source "$PLUGIN_DIR/scripts/lib/agents.sh"
  log() { :; }
  PROGRESS_TRACKING_ENABLED=true
  PROGRESS_FILE="$HOOK_WORKSPACE/progress.json"
  update_agent_status "claude" "completed" 123 0 600 \
    "task-1" "develop" "$HOOK_RESULT_FILE"
); then
  test_pass
else
  test_fail "hook left a lock path that blocks later shell progress updates"
fi

test_case "concurrent SubagentStop and shell writers do not lose progress completions"
CONCURRENT_WORKSPACE="$TEST_TMP_DIR/concurrent-hook-workspace"
CONCURRENT_RESULTS="$CONCURRENT_WORKSPACE/results"
CONCURRENT_TEAMS="$CONCURRENT_WORKSPACE/agent-teams"
mkdir -p "$CONCURRENT_RESULTS" "$CONCURRENT_TEAMS"
CONCURRENT_AGENTS="$TEST_TMP_DIR/concurrent-agents.jsonl"
: > "$CONCURRENT_AGENTS"
for i in $(seq 1 24); do
  concurrent_result="$CONCURRENT_RESULTS/claude-task-${i}.md"
  jq -cn --arg id "agent-${i}" --arg result "$concurrent_result" \
    '{agent_id:$id,dispatch_method:"agent_teams",result_file:$result}' \
    > "$CONCURRENT_TEAMS/task-${i}.json"
  jq -cn --arg task "task-${i}" --arg result "$concurrent_result" \
    '{name:"claude",task_id:$task,phase:"develop",status:"running",started_at:"2026-08-11T00:00:00Z",elapsed_ms:0,cost:0,output_file:$result}' \
    >> "$CONCURRENT_AGENTS"
done
jq -s '{phase:"develop",total_agents:length,completed_agents:0,total_time_ms:0,agents:.}' \
  "$CONCURRENT_AGENTS" > "$CONCURRENT_WORKSPACE/progress.json"

concurrent_pids=""
_runtime_parent_monitor=false
[[ "$-" == *m* ]] && _runtime_parent_monitor=true
set -m
for i in $(seq 1 24); do
  (
    set +m
    printf '{"last_assistant_message":"Done %s","agent_id":"agent-%s","agent_type":"claude"}' "$i" "$i" |
      OCTO_LOCK_WAIT_SECS=15 OCTO_LOCK_RETRY_MILLIS=100 \
      OCTOPUS_WORKSPACE="$CONCURRENT_WORKSPACE" "$HOOK"
  ) &
  concurrent_pids="$concurrent_pids $!"
done
(
  set +m
  source "$PLUGIN_DIR/scripts/lib/validation.sh"
  source "$PLUGIN_DIR/scripts/lib/agents.sh"
  log() { :; }
  PROGRESS_TRACKING_ENABLED=true
  PROGRESS_FILE="$CONCURRENT_WORKSPACE/progress.json"
  OCTO_LOCK_WAIT_SECS=15 OCTO_LOCK_RETRY_MILLIS=100 \
    update_agent_status "claude" "completed" 456 0 600 \
    "task-1" "develop" "$CONCURRENT_RESULTS/claude-task-1.md"
) &
concurrent_pids="$concurrent_pids $!"
[[ "$_runtime_parent_monitor" == true ]] || set +m
for concurrent_pid in $concurrent_pids; do
  wait "$concurrent_pid" || true
done
concurrent_pids=""
if jq -e '
  .total_agents == 24 and
  .completed_agents == 24 and
  .successful_agents == 24 and
  (.agents | length) == 24 and
  ([.agents[] | select(.status == "running")] | length) == 0
' "$CONCURRENT_WORKSPACE/progress.json" >/dev/null; then
  test_pass
else
  test_fail "concurrent hook/shell rewrites lost one or more terminal updates"
fi

test_case "concurrent progress writers preserve parent test fixtures"
if [[ -s "$PARENT_SENTINEL" ]]; then
  test_pass
else
  test_fail "a background progress writer ran the parent EXIT cleanup"
fi

test_case "live progress lock is not reclaimed and a duplicate hook reconciles later"
LOCK_WORKSPACE="$TEST_TMP_DIR/live-lock-workspace"
LOCK_RESULTS="$LOCK_WORKSPACE/results"
LOCK_TEAMS="$LOCK_WORKSPACE/agent-teams"
LOCK_RESULT_FILE="$LOCK_RESULTS/claude-lock-task.md"
mkdir -p "$LOCK_RESULTS" "$LOCK_TEAMS" "$LOCK_WORKSPACE/progress.json.lock"
cat > "$LOCK_TEAMS/lock-task.json" <<EOF
{"agent_id":"lock-agent","dispatch_method":"agent_teams","result_file":"$LOCK_RESULT_FILE"}
EOF
cat > "$LOCK_WORKSPACE/progress.json" <<EOF
{"phase":"develop","total_agents":1,"completed_agents":0,"agents":[{"name":"claude","task_id":"lock-task","phase":"develop","status":"running","started_at":"2026-08-11T00:00:00Z","elapsed_ms":0,"cost":0,"output_file":"$LOCK_RESULT_FILE"}]}
EOF
printf '%s\n' "$$" > "$LOCK_WORKSPACE/progress.json.lock/pid"
printf '%s\n' "$(( $(date +%s) - 120 ))" > "$LOCK_WORKSPACE/progress.json.lock/ts"
LOCK_INPUT='{"last_assistant_message":"Finished after lock release.","agent_id":"lock-agent","agent_type":"claude"}'
printf '%s' "$LOCK_INPUT" | OCTO_LOCK_WAIT_SECS=1 OCTO_LOCK_RETRY_MILLIS=100 \
  OCTOPUS_WORKSPACE="$LOCK_WORKSPACE" "$HOOK"
lock_preserved=false
if [[ -d "$LOCK_WORKSPACE/progress.json.lock" ]] &&
   jq -e '.agents[0].status == "running"' "$LOCK_WORKSPACE/progress.json" >/dev/null; then
  lock_preserved=true
fi
rm -rf "$LOCK_WORKSPACE/progress.json.lock"
printf '%s' "$LOCK_INPUT" | OCTO_LOCK_WAIT_SECS=1 OCTO_LOCK_RETRY_MILLIS=100 \
  OCTOPUS_WORKSPACE="$LOCK_WORKSPACE" "$HOOK"
if [[ "$lock_preserved" == "true" ]] &&
   jq -e '.completed_agents == 1 and .agents[0].status == "completed"' \
     "$LOCK_WORKSPACE/progress.json" >/dev/null &&
   grep -q 'timed out acquiring progress lock' "$LOCK_WORKSPACE/logs/hook-errors.log"; then
  test_pass
else
  test_fail "hook reclaimed a live lock or could not reconcile after the lock cleared"
fi

test_case "hard-aged progress lock with a recycled live PID is reclaimed"
AGED_LOCK_WORKSPACE="$TEST_TMP_DIR/aged-live-lock-workspace"
AGED_LOCK_RESULTS="$AGED_LOCK_WORKSPACE/results"
AGED_LOCK_TEAMS="$AGED_LOCK_WORKSPACE/agent-teams"
AGED_LOCK_RESULT_FILE="$AGED_LOCK_RESULTS/claude-aged-lock-task.md"
mkdir -p "$AGED_LOCK_RESULTS" "$AGED_LOCK_TEAMS" "$AGED_LOCK_WORKSPACE/progress.json.lock"
cat > "$AGED_LOCK_TEAMS/aged-lock-task.json" <<EOF
{"agent_id":"aged-lock-agent","dispatch_method":"agent_teams","result_file":"$AGED_LOCK_RESULT_FILE"}
EOF
cat > "$AGED_LOCK_WORKSPACE/progress.json" <<EOF
{"phase":"develop","total_agents":1,"completed_agents":0,"agents":[{"name":"claude","task_id":"aged-lock-task","phase":"develop","status":"running","started_at":"2026-08-11T00:00:00Z","elapsed_ms":0,"cost":0,"output_file":"$AGED_LOCK_RESULT_FILE"}]}
EOF
printf '%s\n' "$$" > "$AGED_LOCK_WORKSPACE/progress.json.lock/pid"
printf '%s\n' "$(( $(date +%s) - 301 ))" > "$AGED_LOCK_WORKSPACE/progress.json.lock/ts"
AGED_LOCK_INPUT='{"last_assistant_message":"Finished after stale lock recovery.","agent_id":"aged-lock-agent","agent_type":"claude"}'
printf '%s' "$AGED_LOCK_INPUT" | OCTO_LOCK_STALE_SECS=30 OCTO_LOCK_WAIT_SECS=1 \
  OCTO_LOCK_RETRY_MILLIS=100 OCTOPUS_WORKSPACE="$AGED_LOCK_WORKSPACE" "$HOOK"
if [[ ! -e "$AGED_LOCK_WORKSPACE/progress.json.lock" ]] &&
   jq -e '.completed_agents == 1 and .agents[0].status == "completed"' \
     "$AGED_LOCK_WORKSPACE/progress.json" >/dev/null; then
  test_pass
else
  test_fail "hook preserved a hard-aged recycled-PID lock"
fi


# ════════════════════════════════════════════════════════════════════════════
# v10 cancellation, terminal reconciliation, and safe retry contract.
# ════════════════════════════════════════════════════════════════════════════
octo_provider_identity_from_agent_type() { printf '%s\n' "${1%%-*}"; }
get_agent_model() { printf 'fixture-model\n'; }

source "$PROJECT_ROOT/scripts/lib/events.sh"
source "$PROJECT_ROOT/scripts/lib/review.sh"
source "$PROJECT_ROOT/scripts/lib/run-contract.sh"
source "$PROJECT_ROOT/scripts/lib/spawn.sh"
source "$PROJECT_ROOT/scripts/lib/workflows.sh"
log() { :; }

WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
RESULTS_DIR="$WORKSPACE_DIR/results"
PID_FILE="$WORKSPACE_DIR/pids"
OCTOPUS_RUN_ID="cancel-recovery"
mkdir -p "$RESULTS_DIR" "$WORKSPACE_DIR/.octo/agents"

test_case "cancelled process tree terminalizes only with cleanup evidence"
task_group="v10cancel"
task_id="probe-${task_group}-0"
seat_id="$(octo_spawn_contract_seat_id "$task_id")"
result_file="$RESULTS_DIR/codex-${task_id}.md"
printf 'partial output\n' > "$result_file"
octo_spawn_contract_begin "$task_id" codex fixture-model low probe researcher

child_file="$TEST_TMP_DIR/tree-child.pid"
bash -c '
  trap "" TERM
  sleep 300 &
  printf "%s\n" "$!" > "$1"
  wait
' _ "$child_file" &
tree_parent=$!
for _attempt in $(seq 1 100); do [[ -s "$child_file" ]] && break; sleep 0.02; done
tree_child="$(<"$child_file")"
octopus_pid_register "$tree_parent" codex "$task_id" >/dev/null
OCTOPUS_ACTIVE_PROBE_TASK_GROUP="$task_group"
OCTOPUS_ACTIVE_PROBE_SYNTHESIS_PID=""
OCTOPUS_ACTIVE_PROBE_TMUX=false
OCTOPUS_ACTIVE_PROBE_PIDS=("$tree_parent")
OCTOPUS_ACTIVE_PROBE_AGENTS=(codex)
OCTOPUS_ACTIVE_PROBE_TASK_IDS=("$task_id")
octopus_probe_cancel_active TERM
tree_survived=false
for _attempt in $(seq 1 100); do
    if ! kill -0 "$tree_parent" 2>/dev/null && ! kill -0 "$tree_child" 2>/dev/null; then
        break
    fi
    sleep 0.02
done
if kill -0 "$tree_parent" 2>/dev/null || kill -0 "$tree_child" 2>/dev/null; then
    tree_survived=true
    cleanup_tree
fi
wait "$tree_parent" 2>/dev/null || true

snapshot="$WORKSPACE_DIR/runs/$OCTOPUS_RUN_ID/seats.json"
if [[ "$tree_survived" == false ]] &&
   ! kill -0 "$tree_parent" 2>/dev/null && ! kill -0 "$tree_child" 2>/dev/null &&
   jq -e --arg seat "$seat_id" '
      .seats[] | select(.seat_id == $seat) |
      .transition == "cancelled" and
      .execution.cleanup_result == "terminated"
   ' "$snapshot" >/dev/null 2>&1; then
    test_pass
else
    test_fail "process tree survived or cancellation lacks cleanup evidence"
fi

test_case "stale running record reconciles after process exit"
stale_seat="stale-seat"
run_contract_transition "$stale_seat" planned requested_provider=codex requested_model=fixture
run_contract_transition "$stale_seat" starting resolved_provider=codex resolved_model=fixture
run_contract_transition "$stale_seat" authenticated
run_contract_transition "$stale_seat" running
if declare -f run_contract_reconcile_stale >/dev/null 2>&1 &&
   run_contract_reconcile_stale "$stale_seat" 999999 &&
   jq -e --arg seat "$stale_seat" '
      .seats[] | select(.seat_id == $seat) |
      .transition == "failed" and .execution.cleanup_result == "already-exited"
   ' "$snapshot" >/dev/null 2>&1; then
    test_pass
else
    test_fail "stale running seat was not terminalized"
fi

test_case "retry creates a distinct attempt only for non-contributed seats"
failed_seat="retry-source"
run_contract_transition "$failed_seat" planned requested_provider=codex requested_model=fixture attempt_id=attempt-1
run_contract_transition "$failed_seat" failed reason=fixture-failure
retry_seat=""
if declare -f run_contract_retry_seat >/dev/null 2>&1; then
    retry_seat="$(run_contract_retry_seat "$failed_seat" attempt-2 2>/dev/null || true)"
fi

contributed_seat="no-retry"
contributed_output="$TEST_TMP_DIR/contributed.md"
printf 'substantive output\n' > "$contributed_output"
run_contract_transition "$contributed_seat" planned requested_provider=codex requested_model=fixture attempt_id=attempt-1
run_contract_transition "$contributed_seat" starting resolved_provider=codex resolved_model=fixture
run_contract_transition "$contributed_seat" authenticated
run_contract_transition "$contributed_seat" running
run_contract_transition "$contributed_seat" output_received output_file="$contributed_output"
run_contract_transition "$contributed_seat" validated contribution=eligible
run_contract_transition "$contributed_seat" contributed contribution=eligible
set +e
run_contract_retry_seat "$contributed_seat" attempt-2 >/dev/null 2>&1
contributed_retry_rc=$?
set -e
if [[ "$retry_seat" != "$failed_seat" && -n "$retry_seat" && "$contributed_retry_rc" -ne 0 ]] &&
   jq -e --arg seat "$retry_seat" '
      .seats[] | select(.seat_id == $seat) |
      .transition == "planned" and .attempt_id == "attempt-2"
   ' "$snapshot" >/dev/null 2>&1; then
    test_pass
else
    test_fail "retry_seat=$retry_seat contributed_retry_rc=$contributed_retry_rc"
fi

test_case "run records preserve source and cleanup attribution"
attributed="attributed-seat"
if run_contract_transition "$attributed" planned \
      requested_provider=codex requested_model=fixture attempt_id=attempt-source \
      source_sha=deadbeef source_dirty=dirty-blocked checkpoint=probe \
      pid=123 pgid=123 cleanup_result=not-started diff_file=/tmp/change.diff 2>/dev/null &&
   jq -e --arg seat "$attributed" '
      .seats[] | select(.seat_id == $seat) |
      .source == {sha:"deadbeef", dirty_decision:"dirty-blocked"} and
      .execution.checkpoint == "probe" and
      .execution.cleanup_result == "not-started" and
      .process == {pid:"123", pgid:"123"} and
      .artifacts.diff == "/tmp/change.diff"
   ' "$snapshot" >/dev/null 2>&1; then
    test_pass
else
    test_fail "source/process/cleanup attribution is incomplete"
fi

cleanup_tree
test_summary
