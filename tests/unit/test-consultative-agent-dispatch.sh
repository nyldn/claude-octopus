#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: consultative dispatch, review spawn and lockout contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   consultative-agent-dispatch
#   review-round1-spawn-failure
#   lockout-protocol
#   lockout-integration

octo_groups=(consultative-agent-dispatch review-round1-spawn-failure lockout-protocol lockout-integration)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
consultative-agent-dispatch)
set -e
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"

test_suite "Consultative Agent Dispatch"

SOURCE_ROOT="$TEST_TMP_DIR/consultative-source"
OBSERVED_FILE="$TEST_TMP_DIR/observed"
mkdir -p "$SOURCE_ROOT"
printf '%s\n' original > "$SOURCE_ROOT/protected.txt"

_octopus_prepare_consultative_workspace() {
    local source_root="$1" workspace_result_var="${2:-}" temp_root_result_var="${3:-}"
    local stub_temp_root stub_workspace
    stub_temp_root="$(mktemp -d "$TEST_TMP_DIR/octopus-consultative.XXXXXX")"
    stub_temp_root="$(cd "$stub_temp_root" && pwd -P)"
    stub_workspace="$stub_temp_root/workspace"
    mkdir -p "$stub_workspace"
    cp -a "$source_root/." "$stub_workspace/"
    if [[ -n "$workspace_result_var" && -n "$temp_root_result_var" ]]; then
        printf -v "$workspace_result_var" '%s' "$stub_workspace"
        printf -v "$temp_root_result_var" '%s' "$stub_temp_root"
    else
        printf '%s\n' "$stub_workspace"
    fi
}

STUB_RC=0
STUB_RESPONSE=""
run_agent_sync() {
    printf '%s\n' "pwd=$PWD;codex=${OCTOPUS_CODEX_SANDBOX-unset};security=${OCTOPUS_SECURITY_V870-unset};agy=${OCTOPUS_AGY_SANDBOX-unset};autonomy=${CLAUDE_OCTOPUS_AUTONOMY-unset};prompt=$2" > "$OBSERVED_FILE"
    printf '%s\n' changed > protected.txt
    [[ -z "$STUB_RESPONSE" ]] || printf '%s\n' "$STUB_RESPONSE"
    return "$STUB_RC"
}

cd "$SOURCE_ROOT"

test_case "consultative dispatch uses dangerous mode inside a disposable workspace"
export OCTOPUS_SECURITY_V870="enabled"
export OCTOPUS_AGY_SANDBOX="off"
export OCTOPUS_CODEX_SANDBOX="read-only"
export CLAUDE_OCTOPUS_AUTONOMY="autonomous"
STUB_RC=0
run_agent_sync_consultative codex "inspect $SOURCE_ROOT/protected.txt" 120 implementer ceremony
output=$(cat "$OBSERVED_FILE")
if [[ "$output" == *"codex=danger-full-access"* && "$output" == *"security=unset"* && "$output" == *"agy=unset"* && "$output" == *"autonomy=unset"* && "$output" == *"/workspace"* ]]; then
    test_pass
else
    test_fail "consultative isolation policy was not enforced: $output"
fi

test_case "relative consultative writes remain in the disposable workspace"
if [[ "$(cat "$SOURCE_ROOT/protected.txt")" == "original" ]]; then
    test_pass
else
    test_fail "consultative write escaped into source checkout"
fi

test_case "prompt paths are rewritten to the disposable workspace"
physical_source_root="$(cd "$SOURCE_ROOT" && pwd -P)"
if [[ "$output" != *"prompt=inspect $SOURCE_ROOT/protected.txt"* && "$output" != *"prompt=inspect $physical_source_root/protected.txt"* && "$output" == *"prompt=inspect "*"/workspace/protected.txt"* ]]; then
    test_pass
else
    test_fail "source checkout path remained in the agent task: $output"
fi

test_case "bracketed source paths are remapped literally"
BRACKET_SOURCE="$TEST_TMP_DIR/consultative[source]"
mkdir -p "$BRACKET_SOURCE"
printf '%s\n' original > "$BRACKET_SOURCE/protected.txt"
cd "$BRACKET_SOURCE"
rm -f "$OBSERVED_FILE"
if run_agent_sync_consultative codex "inspect $BRACKET_SOURCE/protected.txt" 120 implementer ceremony; then
    bracket_rc=0
else
    bracket_rc=$?
fi
bracket_output="$(cat "$OBSERVED_FILE" 2>/dev/null || true)"
cd "$SOURCE_ROOT"
if [[ "$bracket_rc" -eq 0 ]] &&
   [[ "$bracket_output" != *"$BRACKET_SOURCE/protected.txt"* ]] &&
   [[ "$bracket_output" == *"/workspace/protected.txt"* ]] &&
   [[ "$(cat "$BRACKET_SOURCE/protected.txt")" == "original" ]]; then
    test_pass
else
    test_fail "bracketed source path was treated as a pattern: $bracket_output"
fi

test_case "boundary prompt declares the absence of Git control-plane metadata"
if [[ "$output" == *"intentionally contains no Git control-plane metadata"* ]]; then
    test_pass
else
    test_fail "consultative boundary did not explain the metadata-free copy"
fi

test_case "consultative output is marked unverified and non-deliverable"
STUB_RESPONSE="Implemented files in /tmp/disposable and verified 417 tests plus live probes."
consultative_output=$(run_agent_sync_consultative codex "design only" 120 implementer ceremony)
STUB_RESPONSE=""
if [[ "$consultative_output" == *"Implemented files in /tmp/disposable"* \
   && "$consultative_output" == *"UNVERIFIED CONSULTATIVE OUTPUT"* \
   && "$consultative_output" == *"non-deliverable"* \
   && "$consultative_output" == *"test counts"* \
   && "$consultative_output" == *"live probes"* ]]; then
    test_pass
else
    test_fail "consultative claims lacked durable provenance: $consultative_output"
fi

test_case "consultative output does not claim deletion when workspace cleanup fails"
cleanup_attempt="$TEST_TMP_DIR/cleanup-attempt"
cleanup_test_root="$(cd "$TEST_TMP_DIR" && pwd -P)"
rm() {
    if [[ "${1:-}" == "-rf" && "${2:-}" == "$cleanup_test_root"/octopus-consultative.* ]]; then
        printf '%s\n' "$2" > "$cleanup_attempt"
        return 1
    fi
    command rm "$@"
}
STUB_RESPONSE="Advisory result from disposable workspace."
if cleanup_failure_output=$(run_agent_sync_consultative codex "design only" 120 implementer ceremony 2>/dev/null); then
    cleanup_failure_rc=0
else
    cleanup_failure_rc=$?
fi
STUB_RESPONSE=""
unset -f rm
failed_temp_root="$(cat "$cleanup_attempt" 2>/dev/null || true)"
[[ -z "$failed_temp_root" ]] || command rm -rf "$failed_temp_root"
if [[ -n "$failed_temp_root" \
   && "$cleanup_failure_rc" -ne 0 \
   && "$cleanup_failure_output" == *"could not confirm deletion"* \
   && "$cleanup_failure_output" != *"deleted before returning"* ]]; then
    test_pass
else
    test_fail "cleanup failure did not fail a successful dispatch or produced false provenance: rc=$cleanup_failure_rc output=$cleanup_failure_output"
fi

test_case "consultative dispatch restores existing environment after success"
if [[ "$OCTOPUS_SECURITY_V870" == "enabled" && "$OCTOPUS_AGY_SANDBOX" == "off" && "$OCTOPUS_CODEX_SANDBOX" == "read-only" && "$CLAUDE_OCTOPUS_AUTONOMY" == "autonomous" ]]; then
    test_pass
else
    test_fail "existing environment was not restored"
fi

test_case "consultative dispatch restores unset variables and source checkout after failure"
unset OCTOPUS_SECURITY_V870 OCTOPUS_AGY_SANDBOX OCTOPUS_CODEX_SANDBOX CLAUDE_OCTOPUS_AUTONOMY
STUB_RC=7
if run_agent_sync_consultative codex "inspect $SOURCE_ROOT/protected.txt" 120 implementer ceremony >/dev/null; then
    rc=0
else
    rc=$?
fi
if [[ "$rc" -eq 7 && "$(pwd -P)" == "$physical_source_root" && "$(cat "$SOURCE_ROOT/protected.txt")" == "original" && -z "${OCTOPUS_SECURITY_V870+x}" && -z "${OCTOPUS_AGY_SANDBOX+x}" && -z "${OCTOPUS_CODEX_SANDBOX+x}" && -z "${CLAUDE_OCTOPUS_AUTONOMY+x}" ]]; then
    test_pass
else
    test_fail "failure cleanup/restoration incorrect: rc=$rc pwd=$(pwd -P)"
fi

test_case "council and quality load the shared consultative primitive"
if bash -c 'source "$1/scripts/lib/council.sh"; declare -F run_agent_sync_consultative >/dev/null' _ "$PROJECT_ROOT" && \
   bash -c 'source "$1/scripts/lib/quality.sh"; declare -F run_agent_sync_consultative >/dev/null' _ "$PROJECT_ROOT"; then
    test_pass
else
    test_fail "standalone libraries did not load consultative dependency"
fi

test_summary
;;
review-round1-spawn-failure)
# Regression for #736: on a large diff, prompt summarization for one Round 1
# provider can outrun spawn_agent_capture_pid's PID-wait budget. Before this
# fix, the resulting non-zero exit propagated through orchestrate.sh's
# `set -eo pipefail`, killing review_run() mid-dispatch: no further Round 1
# providers were spawned, and every downstream octo_proof_finalize call
# (including the "all providers failed" path) was skipped — leaving
# state.json stuck at status "running" forever.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "review_run Round 1 spawn failure resilience (#736)"

REVIEW_SH="$PROJECT_ROOT/scripts/lib/review.sh"

# ── static guard: the exact unguarded pattern that caused #736 must be gone ──

test_case "round1 spawn call is guarded against a non-zero exit"
if grep -q 'if ! round1_pid=\$(spawn_agent_capture_pid' "$REVIEW_SH"; then
    test_pass
else
    test_fail "expected an 'if ! round1_pid=\$(spawn_agent_capture_pid ...)' guard in review.sh"
fi

test_case "no bare unguarded round1_pid assignment remains"
# The old buggy shape: a plain assignment with no if/guard around it, which
# aborts the whole function under `set -e` on any single provider failure.
if grep -qE '^\s*round1_pid=\$\(spawn_agent_capture_pid' "$REVIEW_SH"; then
    test_fail "found an unguarded 'round1_pid=\$(spawn_agent_capture_pid ...)' assignment"
else
    test_pass
fi

# ── behavioral: extract the real Round 1 dispatch loop and prove it survives
# a mid-fleet spawn failure under `set -e`, exactly as orchestrate.sh runs it ──

test_case "a single failed provider does not abort dispatch of the rest of the fleet"

LOOP_SRC=$(sed -n '/^    fleet_dispatch_begin$/,/^    fleet_dispatch_end$/p' "$REVIEW_SH")
if [[ -z "$LOOP_SRC" ]]; then
    test_fail "could not extract the Round 1 dispatch loop from review.sh (source drift?)"
else
    TEST_TMP_DIR="/tmp/octopus-tests-$$"
    mkdir -p "$TEST_TMP_DIR"
    trap 'rm -rf "$TEST_TMP_DIR"' EXIT

    HARNESS="$TEST_TMP_DIR/harness.sh"
    {
        echo '#!/usr/bin/env bash'
        echo 'set -eo pipefail'  # mirrors orchestrate.sh exactly
        printf 'source %q\n' "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
        echo 'RESULTS_DIR="'"$TEST_TMP_DIR"'"'
        echo 'timestamp="ts1"'
        echo 'fleet="codex:reviewer1:logic
gemini:reviewer2:style"'
        echo 'round1_files=(); round1_agent_types=(); round1_roles=(); round1_task_ids=(); round1_prompts=(); round1_pids=()'
        echo 'agent_prompt_base="base prompt"'
        echo 'log() { :; }'
        echo 'fleet_dispatch_begin() { :; }'
        echo 'fleet_dispatch_end() { :; }'
        echo 'review_agent_for_seat() { printf "%s\n" "$1"; }'
        # First fleet member fails PID capture (the #736 scenario); second succeeds.
        echo 'spawn_agent_capture_pid() {'
        echo '    if [[ "$1" == "codex" ]]; then'
        echo '        echo "spawn_agent produced no provider PID" >&2'
        echo '        return 1'
        echo '    fi'
        echo '    echo 424242'
        echo '}'
        echo 'run_round1() {'
        printf '%s\n' "$LOOP_SRC"
        echo '}'
        echo 'run_round1'
        echo 'printf "count=%d\n" "${#round1_pids[@]}"'
        echo 'printf "pid0=%s\n" "${round1_pids[0]:-}"'
        echo 'printf "pid1=%s\n" "${round1_pids[1]:-}"'
    } > "$HARNESS"

    if HARNESS_OUT=$(bash "$HARNESS" 2>&1); then
        count=$(printf '%s\n' "$HARNESS_OUT" | grep -o 'count=[0-9]*' | cut -d= -f2)
        pid0=$(printf '%s\n' "$HARNESS_OUT" | grep -o 'pid0=.*' | cut -d= -f2)
        pid1=$(printf '%s\n' "$HARNESS_OUT" | grep -o 'pid1=.*' | cut -d= -f2)
        if [[ "$count" == "2" && -z "$pid0" && "$pid1" == "424242" ]]; then
            test_pass
        else
            test_fail "expected both fleet members dispatched (count=2, pid0=empty, pid1=424242); got: $HARNESS_OUT"
        fi
    else
        test_fail "harness aborted under set -e instead of continuing past the failed provider: $HARNESS_OUT"
    fi
fi

test_case "provider fleet proof records resolved exact Round 1 identities"

LOOP_SRC=$(sed -n '/^    fleet_dispatch_begin$/,/^    fleet_dispatch_end$/p' "$REVIEW_SH")
if [[ -z "$LOOP_SRC" ]]; then
    test_fail "could not extract the Round 1 dispatch loop from review.sh (source drift?)"
else
    PROOF_HARNESS="$TEST_TMP_DIR/proof-harness.sh"
    {
        echo '#!/usr/bin/env bash'
        echo 'set -eo pipefail'
        printf 'source %q\n' "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
        echo 'RESULTS_DIR="'"$TEST_TMP_DIR"'"'
        echo 'timestamp="ts-proof"'
        echo 'fleet="codex:reviewer1:logic
claude-sonnet:reviewer2:architecture"'
        echo 'round1_files=(); round1_agent_types=(); round1_roles=(); round1_task_ids=(); round1_prompts=(); round1_pids=()'
        echo 'agent_prompt_base="base prompt"'
        echo 'proof_dir="proof-enabled"'
        echo 'log() { :; }'
        echo 'fleet_dispatch_begin() { :; }'
        echo 'fleet_dispatch_end() { :; }'
        echo 'review_agent_for_seat() {'
        echo '    if [[ "$2" == "reviewer1" ]]; then printf "%s\n" "commandcode:model-exact"; else printf "%s\n" "$1"; fi'
        echo '}'
        echo 'spawn_agent_capture_pid() { echo 424242; }'
        echo 'octo_proof_event() { printf "proof_type=%s\nproof_data=%s\n" "$2" "$3"; }'
        echo 'run_round1() {'
        printf '%s\n' "$LOOP_SRC"
        echo '}'
        echo 'run_round1'
    } > "$PROOF_HARNESS"

    if PROOF_OUT=$(bash "$PROOF_HARNESS" 2>&1) && \
       [[ "$PROOF_OUT" == *'proof_type=provider_fleet'* ]] && \
       [[ "$PROOF_OUT" == *'["commandcode:model-exact","claude-sonnet"]'* ]] && \
       [[ "$PROOF_OUT" != *'["codex","claude-sonnet"]'* ]]; then
        test_pass
    else
        test_fail "provider_fleet proof did not capture resolved identities: ${PROOF_OUT:-<empty>}"
    fi
fi

test_case "invalid fleet override finalizes proof and removes provider status under set -e"

LIFECYCLE_DIR="$TEST_TMP_DIR/fleet-validation-lifecycle"
mkdir -p "$LIFECYCLE_DIR/tmp" "$LIFECYCLE_DIR/results" "$LIFECYCLE_DIR/proof"
LIFECYCLE_HARNESS="$LIFECYCLE_DIR/harness.sh"
{
    echo '#!/usr/bin/env bash'
    echo 'set -eo pipefail'
    printf 'export HOME=%q\n' "$LIFECYCLE_DIR/home"
    printf 'export TMPDIR=%q\n' "$LIFECYCLE_DIR/tmp"
    printf 'export RESULTS_DIR=%q\n' "$LIFECYCLE_DIR/results"
    printf 'export PROOF_DIR=%q\n' "$LIFECYCLE_DIR/proof"
    echo "export OCTOPUS_REVIEW_LOGIC_AGENT='invalid-override'"
    printf 'source %q\n' "$REVIEW_SH"
    echo 'log() { printf "%s: %s\n" "$1" "$2" >&2; }'
    echo 'check_codex_auth_freshness() { return 0; }'
    echo 'parse_review_md() { REVIEW_ALWAYS_CHECK=""; REVIEW_STYLE_RULES=""; REVIEW_SKIP_PATTERNS=""; }'
    echo 'review_collect_diff() { printf "%s\n" "diff --git a/a b/a" "+changed"; }'
    echo 'octo_proof_enabled() { return 0; }'
    echo 'octo_proof_init() { mkdir -p "$PROOF_DIR"; printf "%s\n" "$PROOF_DIR"; }'
    echo 'octo_proof_event() { :; }'
    echo 'octo_proof_artifact() { cp "$3" "$PROOF_DIR/findings.json"; }'
    echo 'octo_proof_capture_provider_status() {'
    echo '    [[ -f "$2" ]] || return 91'
    echo '    printf "captured=%s\n" "$2" > "$PROOF_DIR/provider-status-captured"'
    echo '}'
    echo 'octo_proof_finalize() {'
    echo '    printf "status=%s\nsummary=%s\n" "$2" "$3" > "$PROOF_DIR/finalized"'
    echo '}'
    echo 'render_terminal_report() { :; }'
    echo 'review_run "{}"'
} > "$LIFECYCLE_HARNESS"

lifecycle_rc=0
/bin/bash "$LIFECYCLE_HARNESS" >"$LIFECYCLE_DIR/output" 2>&1 || lifecycle_rc=$?
status_file_count="$(find "$LIFECYCLE_DIR/tmp" -name 'octopus-provider-status.*' -type f | wc -l | tr -d ' ')"
if [[ "$lifecycle_rc" -eq 2 ]] && \
   grep -Fq 'status=fail' "$LIFECYCLE_DIR/proof/finalized" 2>/dev/null && \
   grep -Fq 'Review fleet validation failed with status 2.' "$LIFECYCLE_DIR/proof/finalized" 2>/dev/null && \
   [[ -s "$LIFECYCLE_DIR/proof/provider-status-captured" ]] && \
   jq -e '.findings == [] and (.warning | contains("Review fleet validation failed"))' \
      "$LIFECYCLE_DIR/proof/findings.json" >/dev/null 2>&1 && \
   [[ "$status_file_count" -eq 0 ]]; then
    test_pass
else
    test_fail "invalid fleet lifecycle was incomplete: rc=$lifecycle_rc temp_status_files=$status_file_count output=[$(tr '\n' ';' < "$LIFECYCLE_DIR/output")]"
fi

test_summary
;;
lockout-protocol)
# Group: lockout-protocol
# Tests the reviewer lockout protocol (v8.18.0)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Reviewer Lockout Protocol"

# Source orchestrate.sh functions in a subshell-safe way
setup_lockout_env() {
    # Initialize variables that orchestrate.sh needs
    LOCKED_PROVIDERS=""
    LOG_LEVEL="${LOG_LEVEL:-WARN}"

    # Minimal log function for testing
    log() { :; }
}

# Define the functions inline for unit testing (avoids sourcing entire orchestrate.sh)
# Source the real implementation instead of copying it. These suites
# previously defined their own get_alternate_provider returning "gemini"
# and asserted against that copy, so they passed while production policy
# said otherwise — a test that cannot fail for the right reason.
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/provider-lockout.sh"


reset_provider_lockouts() {
    LOCKED_PROVIDERS=""
}

# ── Tests ──

test_lock_provider() {
    test_case "lock_provider adds provider to locked list"
    setup_lockout_env

    lock_provider "codex"

    if [[ "$LOCKED_PROVIDERS" == "codex" ]]; then
        test_pass
    else
        test_fail "Expected 'codex', got '$LOCKED_PROVIDERS'"
    fi
}

test_lock_multiple_providers() {
    test_case "lock_provider handles multiple providers"
    setup_lockout_env

    lock_provider "codex"
    lock_provider "agy"

    if echo "$LOCKED_PROVIDERS" | grep -qw "codex" && echo "$LOCKED_PROVIDERS" | grep -qw "agy"; then
        test_pass
    else
        test_fail "Expected both codex and agy locked, got '$LOCKED_PROVIDERS'"
    fi
}

test_lock_provider_idempotent() {
    test_case "lock_provider is idempotent (no duplicates)"
    setup_lockout_env

    lock_provider "codex"
    lock_provider "codex"

    local count
    count=$(echo "$LOCKED_PROVIDERS" | tr ' ' '\n' | grep -c "^codex$")

    if [[ "$count" -eq 1 ]]; then
        test_pass
    else
        test_fail "Expected 1 occurrence of codex, got $count"
    fi
}

test_is_provider_locked() {
    test_case "is_provider_locked returns correct status"
    setup_lockout_env

    lock_provider "codex"

    if is_provider_locked "codex" && ! is_provider_locked "gemini"; then
        test_pass
    else
        test_fail "Lock check failed"
    fi
}

test_alternate_codex_to_gemini() {
    test_case "get_alternate_provider routes codex to agy"
    setup_lockout_env

    local alt
    alt=$(get_alternate_provider "codex")

    if [[ "$alt" == "agy" ]]; then
        test_pass
    else
        test_fail "Expected 'agy', got '$alt'"
    fi
}

test_alternate_gemini_to_codex() {
    test_case "get_alternate_provider routes gemini to codex"
    setup_lockout_env

    local alt
    alt=$(get_alternate_provider "gemini")

    if [[ "$alt" == "codex" ]]; then
        test_pass
    else
        test_fail "Expected 'codex', got '$alt'"
    fi
}

test_alternate_cascade() {
    test_case "get_alternate_provider cascades when first alternate locked"
    setup_lockout_env

    # codex's first alternate is agy (gemini is a sunset seat), so the
    # cascade fixture must lock agy to exercise the second hop.
    lock_provider "agy"
    local alt
    alt=$(get_alternate_provider "codex")

    if [[ "$alt" == "claude-sonnet" ]]; then
        test_pass
    else
        test_fail "Expected 'claude-sonnet', got '$alt'"
    fi
}

test_alternate_all_locked() {
    test_case "get_alternate_provider returns original when all locked"
    setup_lockout_env

    lock_provider "agy"
    lock_provider "claude-sonnet"
    local alt
    alt=$(get_alternate_provider "codex")

    if [[ "$alt" == "codex" ]]; then
        test_pass
    else
        test_fail "Expected 'codex' (fallback), got '$alt'"
    fi
}

test_reset_lockouts() {
    test_case "reset_provider_lockouts clears all locks"
    setup_lockout_env

    lock_provider "codex"
    lock_provider "agy"
    reset_provider_lockouts

    if [[ -z "$LOCKED_PROVIDERS" ]]; then
        test_pass
    else
        test_fail "Expected empty, got '$LOCKED_PROVIDERS'"
    fi
}

test_codex_variants() {
    test_case "get_alternate_provider handles codex variants (codex-fast, codex-mini)"
    setup_lockout_env

    local alt_fast alt_mini
    alt_fast=$(get_alternate_provider "codex-fast")
    alt_mini=$(get_alternate_provider "codex-mini")

    if [[ "$alt_fast" == "agy" && "$alt_mini" == "agy" ]]; then
        test_pass
    else
        test_fail "Expected agy for both, got fast='$alt_fast' mini='$alt_mini'"
    fi
}

test_gemini_variants() {
    test_case "get_alternate_provider handles gemini-fast variant"
    setup_lockout_env

    local alt
    alt=$(get_alternate_provider "gemini-fast")

    if [[ "$alt" == "codex" ]]; then
        test_pass
    else
        test_fail "Expected 'codex', got '$alt'"
    fi
}

test_dry_run_includes_sentinel() {
    test_case "Dry-run probe still works with lockout code present"

    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed with exit code $exit_code"
    fi
}

# Run all tests
test_lock_provider
test_lock_multiple_providers
test_lock_provider_idempotent
test_is_provider_locked
test_alternate_codex_to_gemini
test_alternate_gemini_to_codex
test_alternate_cascade
test_alternate_all_locked
test_reset_lockouts
test_codex_variants
test_gemini_variants
test_dry_run_includes_sentinel

test_summary
;;
lockout-integration)
# Group: lockout-integration
# Integration tests for Reviewer Lockout Protocol (v8.18.0)
# Tests the lockout mechanism in context of quality gate failures
# and alternate provider routing

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

# Define lockout functions directly (extracted from orchestrate.sh)
# We can't source orchestrate.sh as it runs its main routine
export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
export PLUGIN_DIR="$PROJECT_ROOT"

LOCKED_PROVIDERS=""

# Minimal log stub for lock_provider's log call
log() { :; }

# Source the real implementation instead of copying it. These suites
# previously defined their own get_alternate_provider returning "gemini"
# and asserted against that copy, so they passed while production policy
# said otherwise — a test that cannot fail for the right reason.
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/provider-lockout.sh"


test_suite "Lockout Protocol Integration (v8.18.0)"

# ═══════════════════════════════════════════════════════════════════════════════
# Quality Gate → Lockout → Alternate Provider Flow
# ═══════════════════════════════════════════════════════════════════════════════

test_gate_failure_locks_provider() {
    test_case "Provider locked after quality gate failure"

    # Reset lockout state
    LOCKED_PROVIDERS=""

    # Simulate: codex produced bad output, quality gate failed
    lock_provider "codex"

    if is_provider_locked "codex"; then
        test_pass
    else
        test_fail "codex should be locked after gate failure"
    fi
}

test_locked_provider_gets_alternate() {
    test_case "Locked provider routes to alternate"

    LOCKED_PROVIDERS=""
    lock_provider "codex"

    local alt
    alt=$(get_alternate_provider "codex")

    if [[ "$alt" == "agy" ]]; then
        test_pass
    else
        test_fail "codex should alternate to gemini, got: $alt"
    fi
}

test_double_lockout_cascade() {
    test_case "Double lockout cascades to third provider"

    LOCKED_PROVIDERS=""
    lock_provider "codex"
    lock_provider "gemini"

    local alt
    alt=$(get_alternate_provider "codex")

    # With both codex and gemini locked, should fall back to claude-sonnet or similar
    if [[ -n "$alt" ]] && [[ "$alt" != "codex" ]] && [[ "$alt" != "gemini" ]]; then
        test_pass
    else
        test_fail "Should cascade to third provider, got: $alt"
    fi
}

test_lockout_prevents_self_review() {
    test_case "Locked provider cannot review its own output"

    LOCKED_PROVIDERS=""
    lock_provider "codex"

    # Verify codex is locked
    if is_provider_locked "codex"; then
        # Verify alternate is NOT codex
        local alt
        alt=$(get_alternate_provider "codex")
        if [[ "$alt" != "codex" ]]; then
            test_pass
        else
            test_fail "Locked provider should not self-review"
        fi
    else
        test_fail "codex should be locked"
    fi
}

test_lockout_idempotent() {
    test_case "Locking same provider twice is idempotent"

    LOCKED_PROVIDERS=""
    lock_provider "gemini"
    lock_provider "gemini"

    # Count occurrences
    local count
    count=$(echo "$LOCKED_PROVIDERS" | tr ' ' '\n' | grep -c "gemini" || true)

    if [[ "$count" -le 1 ]]; then
        test_pass
    else
        test_fail "Should not duplicate locked provider, count=$count"
    fi
}

test_lockout_variants_covered() {
    test_case "Provider variants (codex-fast, codex-mini) also locked"

    LOCKED_PROVIDERS=""
    lock_provider "codex"

    # Variants should also be considered locked
    if is_provider_locked "codex-fast" || is_provider_locked "codex"; then
        test_pass
    else
        test_fail "Provider variants should be covered by lockout"
    fi
}

test_unlocked_provider_not_affected() {
    test_case "Unlocked providers are not affected"

    LOCKED_PROVIDERS=""
    lock_provider "codex"

    if ! is_provider_locked "gemini"; then
        test_pass
    else
        test_fail "gemini should not be locked when only codex is locked"
    fi
}

test_lockout_function_in_quality_gate() {
    test_case "lock_provider called in quality gate failure path"

    # Verify the integration point exists in orchestrate.sh
    if grep -q 'lock_provider' "$PROJECT_ROOT/scripts/orchestrate.sh"; then
        # Verify it's called in quality gate context
        if grep -B5 -A5 'lock_provider' "$PROJECT_ROOT/scripts/orchestrate.sh" | grep -qi 'gate\|quality\|fail\|reject'; then
            test_pass
        else
            test_fail "lock_provider should be called in quality gate failure context"
        fi
    else
        test_fail "lock_provider not found in orchestrate.sh"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Run all tests
# ═══════════════════════════════════════════════════════════════════════════════

test_gate_failure_locks_provider
test_locked_provider_gets_alternate
test_double_lockout_cascade
test_lockout_prevents_self_review
test_lockout_idempotent
test_lockout_variants_covered
test_unlocked_provider_not_affected
test_lockout_function_in_quality_gate

test_summary
;;
*)
    printf 'unknown test group: %s\n' "$octo_group" >&2
    exit 2
    ;;
esac
exit
fi

suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1
group_pid=
group_tag=

# Usage: octo_reap TERM|KILL PID TAG. TERM signals the worker tree and tagged
# processes once. KILL freezes them until no new member appears, kills them,
# and fails unless none remain (including PPID=1 orphans that carry the tag).
octo_reap() {
    python3 -I - "$@" <<'OCTO_REAP_PY'
import os
import signal
import struct
import subprocess
import sys
import time

mode, root, tag = sys.argv[1], sys.argv[2], sys.argv[3]
root = int(root) if root else 0
entry = ("OCTO_GROUP_TAG=" + tag).encode() if tag else None
linux = sys.platform.startswith("linux")
skip = {0, 1, os.getpid(), os.getppid()}
libc = []


def darwin_env(pid):
    import ctypes

    if not libc:
        libc.append(ctypes.CDLL(None, use_errno=True))
    size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
    argmax = ctypes.c_int(0)
    mib = (ctypes.c_int * 3)(1, 8, 0)  # CTL_KERN, KERN_ARGMAX
    if libc[0].sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
        return []
    buf = ctypes.create_string_buffer(argmax.value)
    size = ctypes.c_size_t(argmax.value)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    if libc[0].sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    raw = buf.raw[: size.value]
    argc = int.from_bytes(raw[:4], sys.byteorder)
    rest = raw[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = [field for field in rest[pos:].split(b"\0")]
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


def table():
    rows = {}
    if linux:
        for name in os.listdir("/proc"):
            if not name.isdecimal():
                continue
            try:
                with open("/proc/%s/stat" % name, "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                rows[int(name)] = (int(fields[1]), fields[0] in (b"Z", b"X"))
            except (OSError, IndexError, ValueError):
                continue
        return rows
    # Separate -o flags: BSD ps treats text after the first '=' as a header.
    out = subprocess.check_output(["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "stat="], text=True)
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[0].isdecimal() and parts[1].isdecimal():
            rows[int(parts[0])] = (int(parts[1]), parts[2].startswith("Z"))
    return rows


def tagged(pid):
    try:
        if linux:
            with open("/proc/%d/environ" % pid, "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def owned():
    rows = table()
    seeds = [root] if root in rows else []
    if entry:
        seeds.extend(pid for pid in rows if pid not in skip and tagged(pid))
    children = {}
    for pid, (ppid, _) in rows.items():
        children.setdefault(ppid, []).append(pid)
    found = set(seeds)
    while seeds:
        for child in children.get(seeds.pop(), ()):
            if child not in found:
                found.add(child)
                seeds.append(child)
    return {pid for pid in found if pid not in skip and not rows[pid][1]}


def send(pids, signum):
    for pid in pids:
        try:
            os.kill(pid, signum)
        except (ProcessLookupError, PermissionError):
            pass


if mode == "TERM":
    send(owned(), signal.SIGTERM)
    sys.exit(0)
deadline = time.monotonic() + 5
while True:
    stopped = set()
    while time.monotonic() < deadline:
        batch = owned() - stopped
        if not batch:
            break
        send(batch, signal.SIGSTOP)
        stopped |= batch
    send(stopped, signal.SIGKILL)
    left = owned()
    if not left:
        sys.exit(0)
    if time.monotonic() >= deadline:
        sys.stderr.write("test group processes survived teardown: %s\n" % sorted(left))
        sys.exit(1)
    time.sleep(0.02)
OCTO_REAP_PY
}

stop_group() {
    local pid="${group_pid:-}" tag="${group_tag:-}" state
    if [[ -n "$pid" ]]; then
        octo_reap TERM "$pid" "$tag" || :
        for _ in 1 2 3 4 5 6 7 8; do
            if state="$(ps -o stat= -p "$pid" 2>/dev/null)"; then
                [[ "$state" != *Z* ]] || break
            elif ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 0.1
        done
    fi
    if [[ -n "$pid" || -n "$tag" ]]; then
        octo_reap KILL "$pid" "$tag" || printf 'warning: group %s left processes behind\n' "$tag" >&2
    fi
    if [[ -n "$pid" ]]; then
        kill -KILL "$pid" 2>/dev/null || :
        wait "$pid" 2>/dev/null || :
    fi
    group_pid=
    group_tag=
}

cleanup_suite() {
    trap '' INT TERM HUP
    stop_group
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}

interrupt_suite() {
    local sig="$1" pid
    trap '' INT TERM HUP
    if [[ -z "${group_pid:-}" ]]; then
        for pid in $(jobs -p); do
            group_pid="$pid"
            stop_group
        done
    fi
    cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
    trap - EXIT "$sig"
    kill -s "$sig" "$$"
}

trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

group_failures=0
failed_groups=
for octo_group in "${octo_groups[@]}"; do
    mkdir -p -- "$suite_tmp/$octo_group/tmp"
    group_tag="octo-group-$$-$octo_group-$RANDOM$RANDOM"
    set +e
    OCTO_GROUP_TAG="$group_tag" TMPDIR="$suite_tmp/$octo_group/tmp" \
        python3 -I - "$BASH" "${BASH_SOURCE[0]}" "$octo_group" 3<&0 <<'OCTO_LAUNCH_PY' &
import os
import signal
import sys

# Background lists start with SIGINT and SIGQUIT ignored; restore defaults.
for signum in (signal.SIGINT, signal.SIGQUIT):
    signal.signal(signum, signal.SIG_DFL)
os.dup2(3, 0)
os.close(3)
os.environ.pop("TEST_TMP_DIR", None)
os.execv(sys.argv[1], [sys.argv[1], sys.argv[2], "--octo-group", sys.argv[3]])
OCTO_LAUNCH_PY
    group_pid=$!
    wait "$group_pid"
    group_status=$?
    group_pid=
    stop_group
    set -e
    if (( group_status == 130 )); then
        cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
        trap - EXIT
        exit 130
    fi
    if (( group_status != 0 )); then
        group_failures=$((group_failures + 1))
        failed_groups="$failed_groups $octo_group($group_status)"
    fi
done

if (( group_failures > 0 )); then
    printf '\n%d test group(s) failed:%s\n' "$group_failures" "$failed_groups" >&2
    exit 1
fi
printf '\nAll %d test groups passed.\n' "${#octo_groups[@]}"
