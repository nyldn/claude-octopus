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
        provider-rejection-classification \
        provider-fallback-single-owner \
        provider-history \
        provider-history-toggle \
        provider-output-capture \
        runtime-provider-labels \
        tangle-correction-provider-fallback \
        tangle-running-subtask-provider-fallback
    exit
fi

c3b_enter_group "$@"
group_name=$2
shift 3

case $group_name in
provider-rejection-classification)
# Regression: a long, valid provider result that merely MENTIONS a context limit
# must not be classified as an oversize provider rejection.
#
# Observed 2026-10-07 on a /octo:review run: both review seats returned valid
# findings JSON discussing an auth service's "verify-context limit". The
# rejection pattern `context limit` matched inside that phrase, so
# classify_agent_output marked both seats failed, review_run logged
# "ALL Round 1 providers failed (2/2) ... No code was actually reviewed",
# and rounds 2 and 3 were skipped while 12 captured findings were discarded.

set -uo pipefail

SCRIPT_DIR="$SUITE_DIR"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Provider rejection classification"

# shellcheck source=/dev/null
source "$REPO_ROOT/scripts/lib/error-tracking.sh" 2>/dev/null || {
    echo "FAIL: could not source error-tracking.sh"
    exit 1
}

TMP="$TEST_TMP_DIR/provider-rejection"
mkdir -p "$TMP"

check() {
    local label="$1" expected="$2" actual="$3"
    test_case "$label"
    if [[ "$actual" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected: $expected; actual: $actual"
    fi
}

status_of() { printf '%s' "${1%%:*}"; }

# 1. The real regression: a long findings document mentioning "verify-context limit".
long_findings="$TMP/long-findings.md"
{
    printf '%s\n' '{"findings":[{"file":"platform.yaml","line":80,"severity":"normal","title":"Ingest and admin share one verify-context rate-limit identity","detail":"Auth-api keys its 200-RPS verify-context limit by service identity, so a burst from either service exhausts the shared bucket."}]}'
    # Pad well past the substantive threshold, as a real seat transcript would be.
    for _ in $(seq 1 200); do
        printf '%s\n' 'Reviewed the cross-org target resolver and the approval queue scope gates.'
    done
} > "$long_findings"
empty_err="$TMP/empty.err"
: > "$empty_err"

result="$(classify_agent_output "$long_findings" 0 codex-standard "$empty_err")"
check "long valid result mentioning a context limit is not a rejection" \
    "ok" "$(status_of "$result")"

# Structured judge answers and quoted tool diagnostics are task data.
judge_answer="$TMP/judge.json"
printf '%s\n' '{"criteria":[{"id":"reliability","score":3.5,"evidence":"The configured context limit is enforced."}],"blockers":[]}' > "$judge_answer"
check "short structured judge answer may discuss context limits" \
    "ok" "$(status_of "$(classify_agent_output "$judge_answer" 0 codex "$empty_err")")"
quoted_error="$TMP/quoted.err"
printf '%s\n' 'tool read from test fixture: Error: Prompt is too long' > "$quoted_error"
check "quoted tool diagnostic does not reject a valid answer" \
    "ok" "$(status_of "$(classify_agent_output "$long_findings" 0 codex "$quoted_error")")"
structured_rejection="$TMP/provider-error.json"
printf '%s\n' '{"error":{"code":"context_length_exceeded","message":"maximum context length exceeded"}}' > "$structured_rejection"
check "structured provider context error remains rejected" \
    "failed" "$(status_of "$(classify_agent_output "$structured_rejection" 0 codex "$empty_err")")"

check "explicit structured stderr error still rejects a structured answer" \
    "failed" "$(status_of "$(classify_agent_output "$judge_answer" 0 codex "$structured_rejection")")"
long_error="$TMP/long-error.json"
{ printf '%s' '{"error":{"code":"context_length_exceeded","message":"'; head -c 5000 /dev/zero | tr '\0' x; printf '%s\n' '"}}'; } > "$long_error"
check "large provider error envelope is not mistaken for substantive work" \
    "failed" "$(status_of "$(classify_agent_output "$long_error" 0 codex "$empty_err")")"

fenced_answer="$TMP/fenced-answer.md"
printf '%s\n' 'The fixture contains this diagnostic:' '```text' 'Error: Prompt is too long' '```' 'The test passed.' > "$fenced_answer"
check "fenced diagnostic quotation is answer data" \
    "ok" "$(status_of "$(classify_agent_output "$fenced_answer" 0 codex "$empty_err")")"

printf '%s\n' '```text' '~~~' 'Error: Prompt is too long' '```' 'The test passed.' > "$fenced_answer"
check "a different marker does not close a quoted code fence" \
    "ok" "$(status_of "$(classify_agent_output "$fenced_answer" 0 codex "$empty_err")")"
printf '%s\n' '````text' '```' 'Error: Prompt is too long' '````' 'The test passed.' > "$fenced_answer"
check "a shorter marker does not close a quoted code fence" \
    "ok" "$(status_of "$(classify_agent_output "$fenced_answer" 0 codex "$empty_err")")"
printf '%s\n' '```text' 'unfinished provider output' 'Error: Prompt is too long' > "$fenced_answer"
check "an unclosed fence cannot hide a provider rejection" \
    "failed" "$(status_of "$(classify_agent_output "$fenced_answer" 0 codex "$empty_err")")"

wrapper_error="$TMP/agy-wrapper.err"
printf '%s\n' 'agy-exec.sh: prompt input is too large (100 bytes > OCTOPUS_AGY_MAX_PAYLOAD_BYTES=32); refusing to dispatch to avoid exhausting agy memory' > "$wrapper_error"
check "the launcher payload guard retains its oversize reason" \
    "failed:Prompt rejected by provider (oversize)" "$(classify_agent_output "$empty_err" 0 agy "$wrapper_error")"

# 2. A genuine short stdout-only rejection is still caught.
short_rejection="$TMP/short-rejection.out"
printf '%s\n' "Error: Prompt is too long: 412000 tokens > maximum context length" > "$short_rejection"
result="$(classify_agent_output "$short_rejection" 0 codex-standard "$empty_err")"
check "short stdout-only oversize rejection is still failed" \
    "failed" "$(status_of "$result")"

context_rejection="$TMP/context-rejection.out"
for kind in length limit window; do
    printf 'Error: context %s reached\n' "$kind" > "$context_rejection"
    check "explicit context $kind reached diagnostic with exit zero is rejected" \
        "failed:Prompt rejected by provider (oversize)" \
        "$(classify_agent_output "$context_rejection" 0 codex-standard "$empty_err")"
done
printf '%s\n' 'Error: context limit reached' > "$context_rejection"
check "context limit reached on stderr rejects a long answer" \
    "failed:Prompt rejected by provider (oversize)" \
    "$(classify_agent_output "$long_findings" 0 codex-standard "$context_rejection")"
printf '%s\n' 'The context limit reached 80 percent during the test.' > "$TMP/discussion"
check "ordinary discussion of a reached context limit remains answer data" \
    "ok" "$(status_of "$(classify_agent_output "$TMP/discussion" 0 codex "$empty_err")")"
printf '%s\n' 'The fixture contains this diagnostic:' '```text' 'Error: context limit reached' '```' 'The test passed.' > "$fenced_answer"
check "a fenced context-limit diagnostic remains answer data" \
    "ok" "$(status_of "$(classify_agent_output "$fenced_answer" 0 codex "$empty_err")")"

# 3. A rejection on the error channel is caught even when stdout holds a long result.
err_rejection="$TMP/rejection.err"
printf '%s\n' "request entity too large" > "$err_rejection"
result="$(classify_agent_output "$long_findings" 0 codex-standard "$err_rejection")"
check "rejection on stderr still wins over a long stdout result" \
    "failed" "$(status_of "$result")"

# 4. The guard itself.
check "octo_output_is_substantive true for a long file" \
    "0" "$(octo_output_is_substantive "$long_findings" && echo 0 || echo 1)"
check "octo_output_is_substantive false for a short file" \
    "1" "$(octo_output_is_substantive "$short_rejection" && echo 0 || echo 1)"
check "octo_output_is_substantive false for a missing file" \
    "1" "$(octo_output_is_substantive "$TMP/does-not-exist" && echo 0 || echo 1)"

# 5. The raw pattern helper keeps its original, unguarded meaning.
check "raw detector still matches the phrase anywhere" \
    "0" "$(octo_file_has_provider_rejection "$long_findings" && echo 0 || echo 1)"

# Configuration is decimal data, including when changed after the library loads.
export OCTO_PROVIDER_REJECTION_MAX_OUTPUT_BYTES
for threshold in abc -1 '1+1' 18446744073709551616 ''; do
    OCTO_PROVIDER_REJECTION_MAX_OUTPUT_BYTES="$threshold"
    result="$(classify_agent_output "$short_rejection" 0 codex-standard "$empty_err")"
    check "invalid threshold '$threshold' retains short rejection detection" \
        "failed" "$(status_of "$result")"
done
OCTO_PROVIDER_REJECTION_MAX_OUTPUT_BYTES=0008
check "leading-zero threshold uses decimal arithmetic" \
    "0" "$(octo_output_is_substantive "$short_rejection" && echo 0 || echo 1)"
OCTO_PROVIDER_REJECTION_MAX_OUTPUT_BYTES=000
check "zero-byte output is not substantive at zero threshold" \
    "1" "$(octo_output_is_substantive "$empty_err" && echo 0 || echo 1)"
OCTO_PROVIDER_REJECTION_MAX_OUTPUT_BYTES=4096
head -c 4096 /dev/zero > "$TMP/boundary"
check "threshold boundary is not substantive" \
    "1" "$(octo_output_is_substantive "$TMP/boundary" && echo 0 || echo 1)"
printf x >> "$TMP/boundary"
check "one byte above threshold is substantive" \
    "0" "$(octo_output_is_substantive "$TMP/boundary" && echo 0 || echo 1)"

# Downstream consumers must retain the launcher's rejection decision even when
# the prompt and output make the combined artifact larger than the threshold.
# shellcheck source=/dev/null
source "$REPO_ROOT/scripts/lib/heuristics.sh"
mkdir "$TMP/results"
for format in legacy framed; do
    artifact="$TMP/results/codex-probe-rejected-$format.md"
    {
        echo '# Agent: codex-standard'
        if [[ "$format" == framed ]]; then
            write_agent_result_prompt /dev/stdout 'Review the service.'
        else
            echo '# Prompt: Review the service.'
        fi
        echo '# Started: 2026-10-07T20:00:00Z'
        printf '## Output\n```\n'
        cat "$long_findings"
        printf '\n```\n## Status: FAILED (Prompt rejected by provider (oversize))\n'
    } > "$artifact"
    check "$format explicit rejection is not usable" \
        "1" "$(probe_result_file_is_usable "$artifact" && echo 0 || echo 1)"
done
ranking_rc=0
ranked_results=$(rank_results_by_signals "$TMP/results") || ranking_rc=$?
check "ranking an all-rejected set returns success" "0" "$ranking_rc"
check "ranking excludes long explicitly rejected artifacts" "" "$ranked_results"

# A quoted status inside provider output must not overrule the launcher status.
artifact="$TMP/results/codex-probe-valid.md"
{
    echo '# Agent: codex-standard'
    write_agent_result_prompt /dev/stdout 'Review the service.'
    echo '# Started: 2026-10-07T20:00:00Z'
    printf '## Output\n```\n'
    cat "$long_findings"
    printf '\n## Status: FAILED (Prompt rejected by provider (oversize))\n'
    printf '```\n## Status: SUCCESS\n'
} > "$artifact"
check "provider text cannot impersonate launcher rejection" \
    "0" "$(probe_result_file_is_usable "$artifact" && echo 0 || echo 1)"
check "ranking retains long valid results that discuss context limits" \
    "$artifact" "$(rank_results_by_signals "$TMP/results")"

test_summary
;;

provider-fallback-single-owner)
# Provider lockout helpers must have exactly one definition.
#
# lock_provider, is_provider_locked, get_alternate_provider,
# reset_provider_lockouts, append_provider_history, read_provider_history and
# build_provider_context were defined twice — in lib/quality.sh and again in
# lib/provider-routing.sh — identical except for the fallback provider.
#
# orchestrate.sh sources quality.sh at :194 and provider-routing.sh at :205, so
# the second definition silently won. The effective fallback for a locked codex
# was therefore `gemini`, whose free tier is sunset and returns
# IneligibleTierError — the recovery path routed to a known-dead seat. The
# surviving quality.sh chain falls back to `agy`, the current Google seat, then
# to Claude for a genuinely separate failure domain.
#
# Nothing about that was visible in either file. It was decided by source order.
set -uo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Provider fallback has a single owner"

LOCKOUT_FNS="lock_provider is_provider_locked get_alternate_provider reset_provider_lockouts append_provider_history read_provider_history build_provider_context"

# The assertion that matters: one definition each, repo-wide. Two definitions
# mean behaviour depends on source order, which is not reviewable.
test_case "each lockout helper is defined exactly once across scripts/"
dupes=""
for fn in $LOCKOUT_FNS; do
    n="$(grep -rlE "^${fn}\(\)" "$PROJECT_ROOT/scripts" 2>/dev/null | grep -c . || true)"
    [[ "${n:-0}" -le 1 ]] || dupes="$dupes ${fn}(${n})"
done
if [[ -z "$dupes" ]]; then
    test_pass
else
    test_fail "defined in more than one file:${dupes} — source order would decide which wins"
fi

test_case "the surviving definitions live in provider-lockout.sh"
missing=""
for fn in $LOCKOUT_FNS; do
    grep -qE "^${fn}\(\)" "$PROJECT_ROOT/scripts/lib/provider-lockout.sh" || missing="$missing $fn"
done
if [[ -z "$missing" ]]; then
    test_pass
else
    test_fail "not found in provider-lockout.sh:${missing}"
fi

# Behavioural check, not just structural: sourcing both files in the real order
# must still yield the intended fallback.
resolve_fallback() {
    bash -c '
        source "$1/scripts/lib/quality.sh" 2>/dev/null
        source "$1/scripts/lib/provider-routing.sh" 2>/dev/null
        LOCKED_PROVIDERS=" $2 "
        get_alternate_provider "$2" 2>/dev/null
    ' _ "$PROJECT_ROOT" "$1" 2>/dev/null | tail -1
}

test_case "a locked codex falls back to agy, not the sunset gemini seat"
got="$(resolve_fallback codex)"
if [[ "$got" == "agy" ]]; then
    test_pass
else
    test_fail "expected agy, got '${got}' — gemini's free tier is sunset (IneligibleTierError), so falling back to it routes into a known-dead seat"
fi

test_case "the fallback survives sourcing provider-routing.sh second"
# Explicitly mirrors orchestrate.sh's order (quality.sh :194, routing :205).
got="$(resolve_fallback codex)"
got2="$(bash -c '
    source "$1/scripts/lib/provider-routing.sh" 2>/dev/null
    source "$1/scripts/lib/quality.sh" 2>/dev/null
    LOCKED_PROVIDERS=" codex "
    get_alternate_provider codex 2>/dev/null
' _ "$PROJECT_ROOT" 2>/dev/null | tail -1)"
if [[ "$got" == "$got2" ]]; then
    test_pass
else
    test_fail "fallback depends on source order: forward='${got}' reversed='${got2}' — that is the bug this suite exists to prevent"
fi

# Guards a vacuous pass: if the helper stops resolving at all, the assertions
# above would compare two empty strings and agree.
test_case "get_alternate_provider actually resolves something"
if [[ -n "$(resolve_fallback codex)" ]]; then
    test_pass
else
    test_fail "resolved empty — the helper is not loading, so the comparisons above prove nothing"
fi

test_case "both consumers source the single owner rather than redefining it"
bad=""
for consumer in quality.sh provider-routing.sh; do
    grep -q 'provider-lockout.sh' "$PROJECT_ROOT/scripts/lib/$consumer" || bad="$bad $consumer"
done
if [[ -z "$bad" ]]; then
    test_pass
else
    test_fail "these do not source the single owner:${bad} — sourcing one of them standalone would leave the helpers undefined"
fi

# Neither original copy had complete coverage: quality.sh keyed on agy, the
# provider-routing.sh copy keyed on gemini. Keeping only one silently dropped
# an arm, so a locked provider was offered itself as its own alternate.
test_case "every routable provider has an alternate that is not itself"
selfref=""
for p in codex gemini gemini-fast agy claude-sonnet; do
    got="$(resolve_fallback "$p")"
    [[ -n "$got" && "$got" != "$p" ]] || selfref="$selfref ${p}(${got:-empty})"
done
if [[ -z "$selfref" ]]; then
    test_pass
else
    test_fail "these resolve to themselves, so lockout never routes anywhere:${selfref}"
fi

test_summary
;;

provider-history)
# Tests per-provider history files (v8.18.0)

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Per-Provider History Files"

# Set up a temp workspace
TEST_WORKSPACE="$TMPDIR/history"

setup_history_env() {
    rm -rf "$TEST_WORKSPACE"
    mkdir -p "$TEST_WORKSPACE"
    WORKSPACE_DIR="$TEST_WORKSPACE"
    LOG_LEVEL="WARN"
    log() { :; }
}

cleanup_history_env() {
    rm -rf "$TEST_WORKSPACE"
}

# Define functions inline for unit testing
append_provider_history() {
    local provider="$1"
    local phase="$2"
    local task_brief="$3"
    local learned="$4"

    local history_dir="${WORKSPACE_DIR}/.octo/providers"
    local history_file="$history_dir/${provider}-history.md"
    mkdir -p "$history_dir"

    local timestamp
    timestamp=$(date -u +%Y-%m-%dT%H:%M:%SZ)

    cat >> "$history_file" << HISTEOF
### ${phase} | ${timestamp}
**Task:** ${task_brief:0:100}
**Learned:** ${learned:0:200}
---
HISTEOF

    local entry_count
    entry_count=$(grep -c "^### " "$history_file" 2>/dev/null || echo "0")
    if [[ "$entry_count" -gt 50 ]]; then
        local excess=$((entry_count - 50))
        local trim_line
        trim_line=$(grep -n "^### " "$history_file" | sed -n "$((excess + 1))p" | cut -d: -f1)
        if [[ -n "$trim_line" && "$trim_line" -gt 1 ]]; then
            tail -n "+$trim_line" "$history_file" > "$history_file.tmp" && mv "$history_file.tmp" "$history_file"
        fi
    fi
}

read_provider_history() {
    local provider="$1"
    local history_file="${WORKSPACE_DIR}/.octo/providers/${provider}-history.md"
    if [[ -f "$history_file" ]]; then
        cat "$history_file"
    fi
}

build_provider_context() {
    local agent_type="$1"
    local base_provider="${agent_type%%-*}"
    local history
    history=$(read_provider_history "$base_provider")
    if [[ -z "$history" ]]; then
        return
    fi
    if [[ ${#history} -gt 2000 ]]; then
        history="${history:0:2000}..."
    fi
    echo "## Provider History (${base_provider})
Recent learnings from this project:
${history}"
}

# ── Tests ──

test_directory_creation() {
    test_case "Creates .octo/providers/ directory on first write"
    setup_history_env

    append_provider_history "codex" "tangle" "implement auth" "Use JWT tokens for stateless auth"

    if [[ -d "$TEST_WORKSPACE/.octo/providers" ]]; then
        test_pass
    else
        test_fail "Directory not created"
    fi
    cleanup_history_env
}

test_file_creation() {
    test_case "Creates provider-specific history file"
    setup_history_env

    append_provider_history "codex" "tangle" "implement auth" "Use JWT tokens"

    if [[ -f "$TEST_WORKSPACE/.octo/providers/codex-history.md" ]]; then
        test_pass
    else
        test_fail "History file not created"
    fi
    cleanup_history_env
}

test_append_behavior() {
    test_case "Appends entries (does not overwrite)"
    setup_history_env

    append_provider_history "gemini" "probe" "research OAuth" "OAuth 2.0 is preferred"
    append_provider_history "gemini" "tangle" "implement OAuth" "Use PKCE flow"

    local count
    count=$(grep -c "^### " "$TEST_WORKSPACE/.octo/providers/gemini-history.md" 2>/dev/null)

    if [[ "$count" -eq 2 ]]; then
        test_pass
    else
        test_fail "Expected 2 entries, got $count"
    fi
    cleanup_history_env
}

test_entry_format() {
    test_case "Entries have correct markdown format"
    setup_history_env

    append_provider_history "codex" "tangle" "build feature" "learned something"

    local content
    content=$(cat "$TEST_WORKSPACE/.octo/providers/codex-history.md")

    if echo "$content" | grep -q "^### tangle |" && \
       echo "$content" | grep -q "^\*\*Task:\*\*" && \
       echo "$content" | grep -q "^\*\*Learned:\*\*" && \
       echo "$content" | grep -q "^---$"; then
        test_pass
    else
        test_fail "Format mismatch: $content"
    fi
    cleanup_history_env
}

test_truncation_at_50() {
    test_case "Truncates at 50 entries (oldest removed)"
    setup_history_env

    # Write 55 entries
    for i in $(seq 1 55); do
        append_provider_history "codex" "tangle" "task $i" "learned $i"
    done

    local count
    count=$(grep -c "^### " "$TEST_WORKSPACE/.octo/providers/codex-history.md" 2>/dev/null)

    if [[ "$count" -le 50 ]]; then
        test_pass
    else
        test_fail "Expected <= 50 entries, got $count"
    fi
    cleanup_history_env
}

test_read_provider_history() {
    test_case "read_provider_history returns history content"
    setup_history_env

    append_provider_history "gemini" "probe" "research APIs" "REST is simple"
    local result
    result=$(read_provider_history "gemini")

    if [[ -n "$result" ]] && echo "$result" | grep -q "REST is simple"; then
        test_pass
    else
        test_fail "History not readable: $result"
    fi
    cleanup_history_env
}

test_read_nonexistent() {
    test_case "read_provider_history returns empty for nonexistent provider"
    setup_history_env

    local result
    result=$(read_provider_history "nonexistent")

    if [[ -z "$result" ]]; then
        test_pass
    else
        test_fail "Expected empty, got: $result"
    fi
    cleanup_history_env
}

test_build_provider_context() {
    test_case "build_provider_context formats history for prompt injection"
    setup_history_env

    append_provider_history "codex" "tangle" "build auth" "JWT works well"
    local ctx
    ctx=$(build_provider_context "codex")

    if echo "$ctx" | grep -q "## Provider History (codex)" && \
       echo "$ctx" | grep -q "JWT works well"; then
        test_pass
    else
        test_fail "Context format wrong: $ctx"
    fi
    cleanup_history_env
}

test_build_context_strips_variant() {
    test_case "build_provider_context handles agent variants (codex-fast -> codex)"
    setup_history_env

    append_provider_history "codex" "tangle" "build auth" "JWT works well"
    local ctx
    ctx=$(build_provider_context "codex-fast")

    if echo "$ctx" | grep -q "## Provider History (codex)"; then
        test_pass
    else
        test_fail "Variant stripping failed: $ctx"
    fi
    cleanup_history_env
}

test_build_context_truncation() {
    test_case "build_provider_context truncates to 2000 chars"
    setup_history_env

    # Write many entries to exceed 2000 chars
    for i in $(seq 1 30); do
        append_provider_history "codex" "tangle" "long task description number $i for testing" "This is a somewhat long learned entry to test truncation behavior of provider history system $i"
    done

    local ctx
    ctx=$(build_provider_context "codex")
    local ctx_len=${#ctx}

    # Context header adds ~60 chars, so total should be close to 2060 + "..."
    if [[ $ctx_len -lt 2200 ]]; then
        test_pass
    else
        test_fail "Context too long: $ctx_len chars"
    fi
    cleanup_history_env
}

test_build_context_empty() {
    test_case "build_provider_context returns empty when no history"
    setup_history_env

    local ctx
    ctx=$(build_provider_context "codex")

    if [[ -z "$ctx" ]]; then
        test_pass
    else
        test_fail "Expected empty, got: $ctx"
    fi
    cleanup_history_env
}

test_dry_run_no_crash() {
    test_case "Dry-run probe still works with provider history code"

    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed: $exit_code"
    fi
}

# Run all tests
test_directory_creation
test_file_creation
test_append_behavior
test_entry_format
test_truncation_at_50
test_read_provider_history
test_read_nonexistent
test_build_provider_context
test_build_context_strips_variant
test_build_context_truncation
test_build_context_empty
test_dry_run_no_crash

test_summary
;;

provider-history-toggle)
# Regression checks for disabling provider history read/write/injection.
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TEST_TMP_DIR="${TEST_TMP_DIR:-/tmp/octopus-tests-$$}"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "provider history toggle"

WORKSPACE_DIR="$TEST_TMP_DIR/provider-history-toggle"
RESULTS_DIR="$WORKSPACE_DIR/results"
LOG_LEVEL="WARN"
log() { :; }

assert_provider_history_toggle_for_script() (
    local script_path="$1"
    rm -rf "$WORKSPACE_DIR"
    mkdir -p "$WORKSPACE_DIR" "$RESULTS_DIR"
    log() { :; }
    source "$script_path"

    export OCTOPUS_PROVIDER_HISTORY=off
    append_provider_history codex tangle "task" "learned"
    [[ ! -e "$(provider_history_dir)/codex-history.md" ]] || return 1

    mkdir -p "$(provider_history_dir)"
    cat > "$(provider_history_dir)/codex-history.md" <<'EOF'
### tangle | 2026-01-01T00:00:00Z
**Task:** stale task
**Learned:** stale learning
---
EOF
    [[ -z "$(read_provider_history codex)" ]] || return 1
    [[ -z "$(build_provider_context codex)" ]] || return 1

    unset OCTOPUS_PROVIDER_HISTORY || true
    rm -rf "$WORKSPACE_DIR"
    mkdir -p "$WORKSPACE_DIR" "$RESULTS_DIR"
    append_provider_history codex tangle "task" "learned"
    local ctx
    ctx="$(build_provider_context codex)"
    [[ "$ctx" == *"Provider History (codex)"* ]] && [[ "$ctx" == *"learned"* ]]
)

test_case "provider-routing.sh honors OCTOPUS_PROVIDER_HISTORY"
if assert_provider_history_toggle_for_script "$PROJECT_ROOT/scripts/lib/provider-routing.sh"; then
    test_pass
else
    test_fail "provider-routing.sh provider history toggle behavior regressed"
fi

test_case "quality.sh honors OCTOPUS_PROVIDER_HISTORY"
if assert_provider_history_toggle_for_script "$PROJECT_ROOT/scripts/lib/quality.sh"; then
    test_pass
else
    test_fail "quality.sh provider history toggle behavior regressed"
fi

test_case "model-qualified provider history writes to the normalized executor file"
rm -rf "$WORKSPACE_DIR"
mkdir -p "$WORKSPACE_DIR" "$RESULTS_DIR"
source "$PROJECT_ROOT/scripts/lib/provider-lockout.sh"
unset OCTOPUS_PROVIDER_HISTORY || true
append_provider_history 'commandcode:stealth/ox-alpha' tangle "task" "model-aware history"
if [[ -f "$(provider_history_dir)/commandcode-history.md" ]] && \
   [[ ! -e "$(provider_history_dir)/commandcode:stealth/ox-alpha-history.md" ]] && \
   grep -Fq 'model-aware history' "$(provider_history_dir)/commandcode-history.md"; then
    test_pass
else
    test_fail "model-qualified provider history was not normalized to commandcode-history.md"
fi


test_case "provider history filename key cannot escape the providers directory"
rm -rf "$WORKSPACE_DIR"
mkdir -p "$WORKSPACE_DIR" "$RESULTS_DIR"
source "$PROJECT_ROOT/scripts/lib/provider-lockout.sh"
unset OCTOPUS_PROVIDER_HISTORY || true
append_provider_history '../../escaped' tangle "task" "safe history"
safe_file="$(find "$(provider_history_dir)" -maxdepth 1 -type f -name '*escaped*-history.md' | head -1)"
if [[ -n "$safe_file" ]] && \
   [[ "$safe_file" == "$(provider_history_dir)/"* ]] && \
   [[ ! -e "$WORKSPACE_DIR/escaped-history.md" ]] && \
   [[ ! -e "$WORKSPACE_DIR/.octo/escaped-history.md" ]]; then
    test_pass
else
    test_fail "provider history path escaped or safe file missing: ${safe_file:-none}"
fi


test_case "concurrent model-qualified seats serialize shared provider history append and trim"
rm -rf "$WORKSPACE_DIR"
mkdir -p "$WORKSPACE_DIR" "$RESULTS_DIR"
source "$PROJECT_ROOT/scripts/lib/provider-lockout.sh"
unset OCTOPUS_PROVIDER_HISTORY || true
for i in $(seq 1 48); do
    append_provider_history 'commandcode:stealth/ox-alpha' tangle "seed-$i" "seed history $i"
done
pids=""
for i in $(seq 49 56); do
    append_provider_history "commandcode:model-$i" tangle "concurrent-$i" "concurrent history $i" &
    pids="$pids $!"
done
for pid in $pids; do wait "$pid"; done
history_file="$(provider_history_dir)/commandcode-history.md"
entry_count="$(grep -c '^### ' "$history_file" 2>/dev/null || true)"
leftovers="$(find "$(provider_history_dir)" -maxdepth 1 \( -name 'commandcode-history.md.tmp.*' -o -name 'commandcode-history.md.lock' \) -print)"
missing=""
for i in $(seq 49 56); do
    grep -Fq "**Task:** concurrent-$i" "$history_file" || missing="$missing $i"
done
if [[ "$entry_count" == '50' ]] && [[ -z "$leftovers" ]] && [[ -z "$missing" ]]; then
    test_pass
else
    test_fail "concurrent history transaction was not serialized: entries=$entry_count leftovers=${leftovers:-none} missing=${missing:-none}"
fi

test_case "provider history lock rejects utility success for an existing lock"
lock_file="$WORKSPACE_DIR/held-history.md"
mkdir "${lock_file}.lock"
printf 'existing owner\n' > "${lock_file}.lock/owner"
if (
    # Simulate a mkdir utility reporting success after losing a creation race.
    mkdir() { return 0; }
    sleep() { :; }
    ! provider_history_lock "$lock_file"
) && [[ "$(cat "${lock_file}.lock/owner")" == 'existing owner' ]]; then
    test_pass
else
    test_fail "provider history admitted a writer into another owner's lock"
fi
rm -rf "${lock_file}.lock"

test_case "provider history lock fails closed when Python is unavailable"
if (
    PATH="$TEST_TMP_DIR/no-python"
    mkdir() { return 0; }
    ! provider_history_lock "$WORKSPACE_DIR/no-runtime-history.md"
); then
    test_pass
else
    test_fail "provider history trusted utility admission without kernel locking"
fi

test_case "provider history append reports write failure and releases its lock"
rm -rf "$WORKSPACE_DIR"
mkdir -p "$(provider_history_dir)/codex-history.md" "$RESULTS_DIR"
source "$PROJECT_ROOT/scripts/lib/provider-lockout.sh"
unset OCTOPUS_PROVIDER_HISTORY || true
if append_provider_history codex tangle "task" "write must fail"; then
    test_fail "provider history append reported success when the history path was a directory"
elif [[ -e "$(provider_history_dir)/codex-history.md.lock" ]]; then
    test_fail "provider history append left its lock behind after a write failure"
else
    test_pass
fi

test_case "provider history fails closed when agent-spec helpers are unavailable"
missing_spec_root="$TEST_TMP_DIR/provider-history-missing-agent-spec"
rm -rf "$missing_spec_root"
mkdir -p "$missing_spec_root/lib" "$missing_spec_root/workspace" "$RESULTS_DIR"
cp "$PROJECT_ROOT/scripts/lib/provider-lockout.sh" "$missing_spec_root/lib/provider-lockout.sh"
missing_spec_rc=0
(
    set +e
    unset -f octo_agent_spec_provider octo_agent_spec_slug
    WORKSPACE_DIR="$missing_spec_root/workspace"
    log() { :; }
    source "$missing_spec_root/lib/provider-lockout.sh"
    append_provider_history codex tangle "task" "must not write without normalization"
) || missing_spec_rc=$?
if [[ "$missing_spec_rc" -ne 127 ]]; then
    test_fail "provider history did not return dependency status 127: rc=$missing_spec_rc"
elif find "$missing_spec_root/workspace" -type f -name '*-history.md' -print | grep -q .; then
    test_fail "provider history wrote a fallback file without agent-spec normalization"
else
    test_pass
fi

test_summary
;;

provider-output-capture)
# Regression coverage for #892: completed providers must not wait on a
# descendant that inherited stdout from the provider process.

set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"
source "$PROJECT_ROOT/scripts/lib/spawn.sh"

test_suite "Provider output capture"

run_with_timeout() {
    shift
    "$@"
}

child_pid_file="$TEST_TMP_DIR/inherited-stdout-child.pid"
input_mode_file="$TEST_TMP_DIR/provider-input.mode"
input_path_file="$TEST_TMP_DIR/provider-input.path"
provider_with_inherited_stdout() {
    printf '%s\n' "$temp_input" > "$input_path_file"
    if stat -f '%Lp' "$temp_input" >/dev/null 2>&1; then
        stat -f '%Lp' "$temp_input" > "$input_mode_file"
    else
        stat -c '%a' "$temp_input" > "$input_mode_file"
    fi
    ( sleep 5 ) &
    printf '%s\n' "$!" > "$child_pid_file"
    printf 'provider completed\n'
}

cleanup_child() {
    local child_pid=""
    child_pid="$(cat "$child_pid_file" 2>/dev/null || true)"
    if [[ "$child_pid" =~ ^[0-9]+$ ]]; then
        kill "$child_pid" 2>/dev/null || true
        wait "$child_pid" 2>/dev/null || true
    fi
}
after_all cleanup_child

test_case "capture returns when the provider exits, not when its descendant closes stdout"
raw_output="$TEST_TMP_DIR/provider.raw"
temp_errors="$TEST_TMP_DIR/provider.err"
temp_input="$TEST_TMP_DIR/provider.in"
start_time="$(date +%s)"
if declare -F octopus_capture_provider_output >/dev/null 2>&1 &&
   octopus_capture_provider_output \
       "research prompt" 30 "$temp_input" "$raw_output" "$temp_errors" \
       provider_with_inherited_stdout; then
    elapsed=$(( $(date +%s) - start_time ))
else
    elapsed=99
fi
if [[ "$elapsed" -lt 3 ]] &&
   grep -q 'provider completed' "$raw_output" 2>/dev/null; then
    test_pass
else
    test_fail "capture waited ${elapsed}s or lost provider output"
fi

test_case "temporary prompt input is removed after capture"
if [[ ! -e "$temp_input" ]]; then
    test_pass
else
    test_fail "provider prompt remained on disk at $temp_input"
fi

test_case "temporary prompt input is private while the provider reads it"
if [[ "$(cat "$input_mode_file" 2>/dev/null || true)" == "600" ]]; then
    test_pass
else
    test_fail "provider prompt input was not created with mode 600"
fi

test_case "temporary prompt input uses an atomic randomized path"
actual_input="$(cat "$input_path_file" 2>/dev/null || true)"
if [[ "$actual_input" == "${temp_input}."* ]] &&
   [[ "$actual_input" != "$temp_input" ]] &&
   [[ ! -e "$actual_input" ]]; then
    test_pass
else
    test_fail "provider input was not an atomically-created randomized file: ${actual_input:-<empty>}"
fi

test_summary
;;

runtime-provider-labels)
set -e
SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT/scripts/lib/validation.sh"
source "$PROJECT_ROOT/scripts/lib/spawn.sh"
source "$PROJECT_ROOT/scripts/lib/workflows.sh"
TEST_TMP_DIR="$TMPDIR/runtime"
mkdir -p "$TEST_TMP_DIR"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT
test_suite "runtime provider labels"

test_case "native OpenAI-compatible runtime identity is captured in artifacts"
tmp="$TEST_TMP_DIR/native-runtime"
mkdir -p "$tmp"
printf '%s\n' 'provider=generic base_url=https://example.invalid/v1 model=deepseek-ai/DeepSeek-V4-Pro cwd=/tmp/project' > "$tmp/raw.out"
: > "$tmp/result.md"
octo_append_runtime_identity "$tmp/result.md" openai-compatible deepseek-ai/DeepSeek-V4-Pro "$tmp/raw.out"
if grep -q -- '- Configured provider: openai-compatible' "$tmp/result.md" && grep -q -- '- Runtime provider: openai-compatible' "$tmp/result.md" && grep -q -- '- Runtime model: deepseek-ai/DeepSeek-V4-Pro' "$tmp/result.md" && grep -q -- '- Routing mismatch: false' "$tmp/result.md"; then
  test_pass
else
  test_fail "native OpenAI-compatible provider/model identity was not captured"
fi

test_case "spawn result header function emits concrete identity values"
header="$TEST_TMP_DIR/header.md"
write_agent_result_header "$header" openai-compatible deepseek-ai/DeepSeek-V4-Pro task-1 reviewer review legacy
if grep -q '^# Executor alias: openai-compatible$' "$header" && grep -q '^# Configured provider: openai-compatible$' "$header" && grep -q '^# Configured model: deepseek-ai/DeepSeek-V4-Pro$' "$header" && grep -q '^# Role: reviewer$' "$header"; then
  test_pass
else
  test_fail "spawn header helper did not emit concrete runtime identity"
fi

test_case "correction log helper interpolates stable identity values"
msg=$(tangle_correction_identity_message 2 delta 1800 openai-compatible deepseek-ai/DeepSeek-V4-Pro)
if [[ "$msg" == *"round=2"* && "$msg" == *"executor_alias=openai-compatible"* && "$msg" == *"configured_provider=openai-compatible"* && "$msg" == *"configured_model=deepseek-ai/DeepSeek-V4-Pro"* ]]; then
  test_pass
else
  test_fail "correction identity message did not interpolate concrete values: $msg"
fi

test_case "runtime identity artifact detects routing mismatch"
tmp="$TEST_TMP_DIR/mismatch"
mkdir -p "$tmp"
printf '%s\n' 'provider=generic base_url=https://example.invalid/v1 model=deepseek-ai/DeepSeek-V4-Pro cwd=/tmp/project' > "$tmp/raw.out"
: > "$tmp/result.md"
octo_append_runtime_identity "$tmp/result.md" openai-compatible gpt-5.5 "$tmp/raw.out"
if grep -q -- '- Configured provider: openai-compatible' "$tmp/result.md" && grep -q -- '- Runtime provider: openai-compatible' "$tmp/result.md" && grep -q -- '- Runtime model: deepseek-ai/DeepSeek-V4-Pro' "$tmp/result.md" && grep -q -- '- Routing mismatch: true' "$tmp/result.md"; then
  test_pass
else
  test_fail "runtime identity did not preserve reported provider/model and mismatch"
fi

test_case "unknown runtime identity is explicit rather than inferred"
out=$(wrap_cli_output codex "plain response without identity metadata")
if grep -q 'runtime-provider="codex"' <<<"$out" && grep -q 'runtime-model="unknown"' <<<"$out"; then
  test_pass
else
  test_fail "missing runtime identity was inferred or omitted"
fi

test_case "all central role events use stable identity fields"
missing=0
for file in spawn.sh council.sh debate.sh parallel.sh review.sh; do
  grep -q 'executor_alias=' "$PROJECT_ROOT/scripts/lib/$file" || missing=1
  grep -q 'runtime_provider=' "$PROJECT_ROOT/scripts/lib/$file" || missing=1
  grep -q 'runtime_model=' "$PROJECT_ROOT/scripts/lib/$file" || missing=1
done
if [[ "$missing" -eq 0 ]] && grep -q 'council_role="chair"' "$PROJECT_ROOT/scripts/lib/council.sh" && grep -q 'synthesis_strategy="debate"' "$PROJECT_ROOT/scripts/lib/debate.sh"; then
  test_pass
else
  test_fail "one or more role events still lack stable identity/role fields"
fi

test_case "design review seat labels use resolved provider and model identity"
get_agent_model() {
  case "$1:$3" in
    commandcode:implementer) echo "deepseek/deepseek-v4-pro" ;;
    commandcode-research:researcher) echo "minimaxai/minimax-m3" ;;
    *) echo "unresolved" ;;
  esac
}
label=$(octo_provider_identity_label commandcode implementer)
research_label=$(octo_provider_identity_label commandcode-research researcher)
if [[ "$label" == "commandcode / deepseek/deepseek-v4-pro (executor: commandcode)" ]] && \
   [[ "$research_label" == "commandcode / minimaxai/minimax-m3 (executor: commandcode-research)" ]]; then
  test_pass
else
  test_fail "design review labels did not expose resolved runtime identity: $label | $research_label"
fi

run_design_review_dispatch_probe() {
  local mode="$1"
  local dispatch_log="$2"
  local event_log="${3:-${dispatch_log}.events}"
  env "MODE=${mode}" "PROJECT_ROOT=${PROJECT_ROOT}" "DISPATCH_LOG=${dispatch_log}" "EVENT_LOG=${event_log}" \
    "WORKSPACE_DIR=${TEST_TMP_DIR}/workspace-${mode}" "DRY_RUN=false" "OCTOPUS_CEREMONIES=true" \
  bash -c '
    set -e
    mkdir -p "$WORKSPACE_DIR"
    source "$PROJECT_ROOT/scripts/lib/quality.sh"
    if [[ "$MODE" == "role" ]]; then
      export "OCTOPUS_DESIGN_REVIEW_IMPLEMENTER_AGENT=role-implementer"
      export "OCTOPUS_DESIGN_REVIEW_RESEARCHER_AGENT=role-researcher"
      export "OCTOPUS_DESIGN_REVIEW_CODE_REVIEWER_AGENT=role-reviewer"
      export "OCTOPUS_DESIGN_REVIEW_SYNTHESIZER_AGENT=role-synthesizer"
      export "OCTOPUS_DESIGN_REVIEW_CODEX_AGENT=legacy-codex"
      export "OCTOPUS_DESIGN_REVIEW_AGY_AGENT=legacy-agy"
      export "OCTOPUS_DESIGN_REVIEW_CLAUDE_AGENT=legacy-claude"
      export "OCTOPUS_DESIGN_REVIEW_SYNTH_AGENT=legacy-synth"
    else
      unset OCTOPUS_DESIGN_REVIEW_IMPLEMENTER_AGENT OCTOPUS_DESIGN_REVIEW_RESEARCHER_AGENT OCTOPUS_DESIGN_REVIEW_CODE_REVIEWER_AGENT OCTOPUS_DESIGN_REVIEW_SYNTHESIZER_AGENT
      export "OCTOPUS_DESIGN_REVIEW_CODEX_AGENT=legacy-codex"
      if [[ "$MODE" == "gemini" ]]; then
        unset OCTOPUS_DESIGN_REVIEW_AGY_AGENT
        export "OCTOPUS_DESIGN_REVIEW_GEMINI_AGENT=legacy-gemini"
      else
        export "OCTOPUS_DESIGN_REVIEW_AGY_AGENT=legacy-agy"
        unset OCTOPUS_DESIGN_REVIEW_GEMINI_AGENT
      fi
      export "OCTOPUS_DESIGN_REVIEW_CLAUDE_AGENT=legacy-claude"
      export "OCTOPUS_DESIGN_REVIEW_SYNTH_AGENT=legacy-synth"
    fi
    : > "$DISPATCH_LOG"
    : > "$EVENT_LOG"
    # Probe fake seat aliases without inheriting repository/user allowlist policy.
    octo_provider_allowed() { return 0; }
    run_agent_sync_consultative() {
      printf "%s|%s|%s\n" "$1" "$4" "$5" >> "$DISPATCH_LOG"
      printf "%s\n" \
        "- Use a bounded implementation path with explicit dependencies and stable interfaces." \
        "- Preserve runtime identity fields and isolate failures at each review seat boundary." \
        "- Verify dispatch order, lifecycle events, fallback behavior, and synthesis output."
    }
    octo_provider_identity_label() { printf "%s\n" "$1"; }
    octo_provider_identity_from_agent_type() { printf "%s\n" "$1"; }
    get_agent_model() { printf "test-model\n"; }
    octo_event_emit() {
      local event="$1"
      shift
      printf "%s" "$event" >> "$EVENT_LOG"
      local arg
      for arg in "$@"; do printf "|%s" "$arg" >> "$EVENT_LOG"; done
      printf "\n" >> "$EVENT_LOG"
    }
    write_structured_decision() { :; }
    log() { :; }
    design_review_ceremony "test task" >/dev/null 2>&1 || true
  '
}

test_case "design review role overrides win over legacy provider-named overrides at runtime"
role_log="$TEST_TMP_DIR/role-precedence.log"
run_design_review_dispatch_probe role "$role_log"
if grep -q '^role-implementer|design-feasibility-reviewer|ceremony$' "$role_log" &&
   grep -q '^role-researcher|design-research-reviewer|ceremony$' "$role_log" &&
   grep -q '^role-reviewer|design-code-reviewer|ceremony$' "$role_log" &&
   grep -q '^role-synthesizer|design-synthesizer|ceremony$' "$role_log" &&
   ! grep -q 'legacy-' "$role_log"; then
  test_pass
else
  test_fail "semantic role override did not take precedence over legacy provider override"
fi

test_case "legacy provider-named design review overrides remain runtime fallbacks"
legacy_log="$TEST_TMP_DIR/legacy-fallback.log"
run_design_review_dispatch_probe legacy "$legacy_log"
if grep -q '^legacy-codex|design-feasibility-reviewer|ceremony$' "$legacy_log" &&
   grep -q '^legacy-agy|design-research-reviewer|ceremony$' "$legacy_log" &&
   grep -q '^legacy-claude|design-code-reviewer|ceremony$' "$legacy_log" &&
   grep -q '^legacy-synth|design-synthesizer|ceremony$' "$legacy_log"; then
  test_pass
else
  test_fail "legacy provider override did not remain a functional fallback"
fi

test_case "legacy GEMINI design review override remains secondary researcher fallback"
gemini_log="$TEST_TMP_DIR/gemini-fallback.log"
run_design_review_dispatch_probe gemini "$gemini_log"
if grep -q '^legacy-gemini|design-research-reviewer|ceremony$' "$gemini_log" &&
   ! grep -q '^legacy-agy|design-research-reviewer|ceremony$' "$gemini_log"; then
  test_pass
else
  test_fail "legacy GEMINI override did not remain the secondary researcher fallback"
fi

event_has_field() {
  local event="$1" expected="$2"
  case "|${event}|" in
    *"|${expected}|"*) return 0 ;;
    *) return 1 ;;
  esac
}

test_case "design review synthesis events carry stable executor and role identity"
synthesis_dispatch_log="$role_log"
synthesis_event_log="${role_log}.events"
start_count="$(grep -Fc 'synthesis.start|' "$synthesis_event_log" || true)"
end_count="$(grep -Fc 'synthesis.end|' "$synthesis_event_log" || true)"
start_line="$(grep -Fn 'synthesis.start|' "$synthesis_event_log" | cut -d: -f1)"
end_line="$(grep -Fn 'synthesis.end|' "$synthesis_event_log" | cut -d: -f1)"
start_event="$(grep -F 'synthesis.start|' "$synthesis_event_log")"
end_event="$(grep -F 'synthesis.end|' "$synthesis_event_log")"
if [[ "$start_count" == 1 ]] &&
   [[ "$end_count" == 1 ]] &&
   [[ "$start_line" =~ ^[0-9]+$ ]] && [[ "$end_line" =~ ^[0-9]+$ ]] &&
   [[ "$start_line" -lt "$end_line" ]] &&
   event_has_field "$start_event" "executor_alias=role-synthesizer" &&
   event_has_field "$start_event" "configured_provider=role-synthesizer" &&
   event_has_field "$start_event" "configured_model=test-model" &&
   event_has_field "$start_event" "runtime_provider=unknown" &&
   event_has_field "$start_event" "runtime_model=unknown" &&
   event_has_field "$start_event" "role=design-synthesizer" &&
   event_has_field "$end_event" "executor_alias=role-synthesizer" &&
   event_has_field "$end_event" "configured_provider=role-synthesizer" &&
   event_has_field "$end_event" "configured_model=test-model" &&
   event_has_field "$end_event" "runtime_provider=unknown" &&
   event_has_field "$end_event" "runtime_model=unknown" &&
   event_has_field "$end_event" "role=design-synthesizer"; then
  test_pass
else
  test_fail "design review synthesis events lack stable lifecycle identity fields: start=$start_event end=$end_event"
fi

test_case "design review synthesis prompt no longer uses historical provider headings"
if ! grep -q '^CODEX APPROACH:' "$PROJECT_ROOT/scripts/lib/quality.sh" && \
   ! grep -q '^GEMINI APPROACH:' "$PROJECT_ROOT/scripts/lib/quality.sh" && \
   ! grep -q '^SONNET APPROACH:' "$PROJECT_ROOT/scripts/lib/quality.sh" && \
   grep -q 'SEAT 1 - ${seat_1_label}:' "$PROJECT_ROOT/scripts/lib/quality.sh"; then
  test_pass
else
  test_fail "historical provider headings remain in the design review synthesis prompt"
fi

test_summary
;;

tangle-correction-provider-fallback)
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "tangle correction round moves off a dead provider"

unset OCTO_ALLOWED_PROVIDERS
mkdir -p "$TEST_TMP_DIR/provider-allowlist"
export OCTOPUS_CONFIG_DIR="$TEST_TMP_DIR/provider-allowlist"

STUB_BIN="$TEST_TMP_DIR/correction-fallback-bin"
mkdir -p "$STUB_BIN"
printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/codex"
chmod +x "$STUB_BIN/codex"

run_correction() (
    local name="$1"
    SCENARIO="$2"
    local allowlist="${3:-}"
    local dir="$TEST_TMP_DIR/correction-fallback-$name"
    rm -rf "$dir"
    mkdir -p "$dir"
    export HOME="$dir/home"
    mkdir -p "$HOME"
    if [[ -n "$allowlist" ]]; then
        export OCTO_ALLOWED_PROVIDERS="$allowlist"
    fi
    PATH="$STUB_BIN:$PATH"

    source "$PROJECT_ROOT/scripts/lib/testing.sh"
    source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-allowlist.sh"
    source "$PROJECT_ROOT/scripts/lib/quota-watcher.sh"
    source "$PROJECT_ROOT/scripts/provider-router.sh"
    source "$PROJECT_ROOT/scripts/lib/workflows.sh"

    RESULTS_DIR="$dir/results"
    WORKSPACE_DIR="$dir/workspace"
    REPO_DIR="$dir/repo"
    _PROVIDER_STATE_DIR="$dir/provider-state"
    CAPTURE="$dir/capture"
    mkdir -p "$RESULTS_DIR" "$WORKSPACE_DIR" "$REPO_DIR" "$_PROVIDER_STATE_DIR"
    : > "$CAPTURE"
    git -C "$REPO_DIR" init -q
    printf 'base\n' > "$REPO_DIR/tracked"
    git -C "$REPO_DIR" add tracked
    git -C "$REPO_DIR" -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm base

    log() { :; }
    tangle_normal_findings_summary() { printf 'app.ts:1 blocking finding\n'; }
    tangle_correction_strategy_prompt() { :; }
    tangle_resolve_repo_root() { printf '%s\n' "$REPO_DIR"; }
    tangle_scope_contamination_summary() { :; }
    get_agent_model() { printf 'fixture-model\n'; }

    case "$SCENARIO" in
        circuit-before) date +%s > "$_PROVIDER_STATE_DIR/codex.cooldown" ;;
        quota-before) octo_quota_mark_dead codex ;;
        quota-tracked-edit) printf 'edit\n' > "$REPO_DIR/tracked" ;;
        quota-untracked-edit) printf 'edit\n' > "$REPO_DIR/untracked" ;;
    esac

    run_agent_sync() {
        local agent="$1"
        printf 'dispatch %s\n' "$agent" >> "$CAPTURE"
        if [[ "$agent" == codex ]]; then
            case "$SCENARIO" in
                quota-during) octo_quota_mark_dead codex ;;
                quota-interrupted-wrapper|quota-missing-record)
                    octo_quota_mark_dead codex
                    if [[ "$SCENARIO" == quota-interrupted-wrapper ]]; then
                        exec bash -c 'kill -KILL "$$"'
                    fi
                    exit 0
                    ;;
                quota-invalid-record)
                    octo_quota_mark_dead codex
                    printf() { builtin printf 'invalid\n'; }
                    return 1
                    ;;
                quota-tracked-edit)
                    printf 'next\n' > "$REPO_DIR/tracked"
                    octo_quota_mark_dead codex
                    ;;
                quota-untracked-edit)
                    printf 'next\n' > "$REPO_DIR/untracked"
                    octo_quota_mark_dead codex
                    ;;
                circuit-during) date +%s > "$_PROVIDER_STATE_DIR/codex.cooldown" ;;
            esac
            if octo_quota_is_dead codex || ! is_provider_available codex; then
                printf "ERROR: You've hit your usage limit.\n"
                return 1
            fi
            if [[ "$SCENARIO" == fails-healthy ]]; then
                printf 'ERROR: the fix did not compile\n'
                return 1
            fi
        fi
        printf 'edited by %s\n' "$agent" > "$REPO_DIR/tracked"
        printf 'fixed the finding\n'
    }

    local rc=0
    tangle_apply_review_corrections "prompt" "$dir/context.md" "$dir/findings.json" 1 codex delta >/dev/null 2>&1 || rc=$?
    printf 'rc=%s status=%s\n' "$rc" "${TANGLE_CORRECTION_STATUS:-}"
    cat "$CAPTURE"
    if [[ "$SCENARIO" == quota-during && "$rc" == 0 ]]; then
        local failures=("$RESULTS_DIR"/tangle-review-corrections-1-codex-*.md)
        if [[ ${#failures[@]} != 1 || ! -f "${failures[0]}" ]] ||
            ! grep -Fq 'FAILED - NO PROGRESS' "${failures[0]}"; then
            printf 'The original failed correction transcript was not retained.\n'
        fi
        if ! grep -Fq 'Status: SUCCESS' "$TANGLE_CORRECTION_FILE"; then
            printf 'The latest correction transcript did not record success.\n'
        fi
    fi
)

expect_correction() {
    local title="$1" expected="$2"
    shift 2
    test_case "$title"
    local got
    got="$(run_correction "$@")"
    if [[ "$got" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected:
$expected
got:
$got"
    fi
}

expect_correction "a healthy codex runs the correction round itself" \
"rc=0 status=completed
dispatch codex" \
    healthy healthy

expect_correction "a stale codex route does not override the claude-only allowlist" \
"rc=0 status=completed
dispatch claude-sonnet" \
    stale-route healthy claude

expect_correction "codex quota-dead before the round: the round runs on claude-sonnet" \
"rc=0 status=completed
dispatch claude-sonnet" \
    quota-before quota-before

expect_correction "codex circuit open before the round: the round runs on claude-sonnet" \
"rc=0 status=completed
dispatch claude-sonnet" \
    circuit-before circuit-before

expect_correction "codex dies during the round without writing: the same round reruns on claude-sonnet" \
"rc=0 status=completed
dispatch codex
dispatch claude-sonnet" \
    quota-during quota-during

expect_correction "a circuit opens during a correction without writes" \
"rc=0 status=completed
dispatch codex
dispatch claude-sonnet" \
    circuit-during circuit-during

for file_kind in tracked untracked; do
    expect_correction "an equal-size edit to an existing $file_kind file keeps the partial correction" \
"rc=0 status=failed-partial
dispatch codex" \
        "quota-$file_kind-edit" "quota-$file_kind-edit"
done

expect_correction "a provider lost during the round stops when the allowlist has no fallback" \
"rc=1 status=provider-unavailable
dispatch codex" \
    exhausted quota-during codex

expect_correction "a failure with codex still healthy is not retried elsewhere" \
"rc=1 status=failed-no-progress
dispatch codex" \
    fails-healthy fails-healthy

expect_correction "allowlist 'codex' with codex dead dispatches nothing and stops the loop" \
"rc=1 status=provider-unavailable" \
    allowlist-codex-only quota-before "codex"

for scenario in quota-interrupted-wrapper quota-missing-record quota-invalid-record; do
    expect_correction "$scenario stops the round without launching a fallback" \
"rc=1 status=interrupted-partial
dispatch codex" \
        "$scenario" "$scenario"
done

test_summary
;;

tangle-running-subtask-provider-fallback)
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "tangle reruns a subtask whose provider died while it ran"

export OCTOPUS_TANGLE_CODE_REVIEW=false
unset OCTO_ALLOWED_PROVIDERS
mkdir -p "$TEST_TMP_DIR/provider-allowlist"
export OCTOPUS_CONFIG_DIR="$TEST_TMP_DIR/provider-allowlist"

STUB_BIN="$TEST_TMP_DIR/running-fallback-bin"
mkdir -p "$STUB_BIN"
printf '#!/bin/sh\nexit 0\n' > "$STUB_BIN/codex"
chmod +x "$STUB_BIN/codex"

load_fixture() {
    local dir="$1" allowlist="$2"
    rm -rf "$dir"
    mkdir -p "$dir/home" "$dir/repo"
    export HOME="$dir/home"
    if [[ -n "$allowlist" ]]; then
        export OCTO_ALLOWED_PROVIDERS="$allowlist"
    fi
    PATH="$STUB_BIN:$PATH"
    PLUGIN_DIR="$PROJECT_ROOT"

    source "$PROJECT_ROOT/scripts/lib/testing.sh"
    source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-allowlist.sh"
    source "$PROJECT_ROOT/scripts/lib/quota-watcher.sh"
    source "$PROJECT_ROOT/scripts/provider-router.sh"
    source "$PROJECT_ROOT/scripts/lib/agent-utils.sh"
    source "$PROJECT_ROOT/scripts/lib/workflows.sh"
    source "$PROJECT_ROOT/scripts/lib/spawn.sh"

    git -C "$dir/repo" init -q
    printf 'fixture\n' > "$dir/repo/README.md"
    git -C "$dir/repo" add README.md
    git -C "$dir/repo" -c user.name=fixture -c user.email=fixture@example.invalid commit -qm fixture
    PROJECT_ROOT="$dir/repo"
    cd "$dir/repo"

    CYAN="" GREEN="" MAGENTA="" YELLOW="" NC=""
    TMUX_MODE=false
    DRY_RUN=false
    SUPPORTS_PARALLEL_FILE_SAFETY=false
    SUPPORTS_CONTINUATION=false
    RESULTS_DIR="$dir/results"
    LOGS_DIR="$RESULTS_DIR/logs"
    WORKSPACE_DIR="$dir/workspace"
    _PROVIDER_STATE_DIR="$dir/provider-state"
    CAPTURE="$dir/capture"
    mkdir -p "$WORKSPACE_DIR/.octo/agents" "$LOGS_DIR" "$_PROVIDER_STATE_DIR"
    : > "$CAPTURE"

    log() { :; }
    octopus_tangle_cancel_active() { :; }
}

kill_provider() {
    case "$1" in
        circuit) date +%s > "$_PROVIDER_STATE_DIR/codex.cooldown" ;;
        quota) octo_quota_mark_dead codex ;;
        claude) octo_quota_mark_dead claude ;;
    esac
}

write_result() {
    local agent="$1" task_id="$2" status="$3"
    [[ "$agent" != claude-opus-fast ]] || agent=claude-opus
    printf '%s\n' "# Agent: $agent" "# Task ID: $task_id" "# Role: implementer" \
        "# Prompt: Add the two org scopes." "# Started: fixture" "" "## Output" "fixture" "" \
        "## Status: $status" > "$RESULTS_DIR/${agent}-${task_id}.md"
}

run_develop() (
    local name="$1"
    SCENARIO="$2"
    load_fixture "$TEST_TMP_DIR/running-fallback-$name" "${3:-}"

    octopus_phase_banner() { :; }
    display_workflow_cost_estimate() { return 0; }
    reset_provider_lockouts() { :; }
    design_review_ceremony() { :; }
    fleet_dispatch_begin() { :; }
    fleet_dispatch_end() { :; }
    validate_tangle_results() { :; }
    log() {
        case "$2" in
            "Subtask "*" finished with status: "*)
                printf '%s\n' "${2##*: }" >> "$CAPTURE.failure-status"
                ;;
        esac
    }
    case "$SCENARIO" in
        deadline) tangle_subtask_wait_deadline() { printf '1\n'; } ;;
        boundary) tangle_subtask_wait_deadline() { printf '4102444800\n'; } ;;
    esac
    if [[ "$SCENARIO" == replacement-unavailable ]]; then
        mv() {
            command mv "$@" || return
            [[ "${2:-}" != *.provider-unavailable ]] || kill_provider claude
        }
    fi
    case "$SCENARIO" in
        legacy-fast) octopus_execution_profile_provider() { printf 'claude-opus-fast\n'; } ;;
        replacement-alias) octopus_execution_profile_provider() { printf 'codex-standard\n'; } ;;
    esac

    run_agent_sync() {
        if [[ "${OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED:-}" == "tangle-decomposition-adequacy" ]]; then
            printf '%s\n' 'VERDICT: PASS' 'REASONS: fixture decomposition is adequate' 'SCOPE_REVIEW: NONE'
            return 0
        fi
        cat <<'EOF'
<external-cli-output provider="codex" trust="untrusted">
1. [CODING] Declare scopes — Files: src/scopes.ts — Task: Add the two org scopes.
2. [CODING] Add storage primitives — Files: src/storage.ts — Task: Add the outbox helpers.
</external-cli-output>
EOF
    }

    attempt_dies() {
        local agent="$1" task_id="$2" spawned="$3"
        [[ "$task_id" == *-0 ]] || return 1
        case "$SCENARIO" in
            replacement-dies) [[ "$spawned" -eq 0 || "$agent" == claude-sonnet ]] ;;
            *) [[ "$spawned" -eq 0 ]] ;;
        esac
    }

    spawn_agent_capture_pid() {
        local agent="$1" task_id="$3" role="$4" phase="$5" provider spawned
        cat >/dev/null || true
        printf 'attempt %s %s\n' "$task_id" "$agent" >> "$CAPTURE"
        [[ "$task_id" != *-0 || "$2" == *"Add the two org scopes."* ]] || printf 'lost prompt %s\n' "$task_id" >> "$CAPTURE"
        if [[ "$agent" == claude-sonnet ]]; then
            case "$SCENARIO" in
                replacement-alias)
                    octo_quota_clear_dead codex
                    return 75
                    ;;
                replacement-refused) return 75 ;;
                replacement-uncertain) return 1 ;;
            esac
        fi
        provider="$(octo_agent_spec_provider "$agent")"
        is_provider_available "$provider" || return 1
        octo_quota_is_dead "$provider" && return 1
        spawned=$(grep -c '^spawned ' "$CAPTURE" || true)
        printf 'spawned %s %s|%s\n' "$task_id" "$agent" "$role" >> "$CAPTURE"
        if [[ "$SCENARIO" == boundary && "$agent" == claude-sonnet ]]; then
            if octopus_tangle_execution_boundary_required &&
               [[ "${OCTOPUS_TANGLE_WORKTREE:-}" == "$PROJECT_ROOT" &&
                  "${OCTOPUS_TANGLE_RESULTS_DIR:-}" == "$RESULTS_DIR" ]]; then
                printf 'boundary configured\n' >> "$CAPTURE"
            else
                printf 'boundary missing\n' >> "$CAPTURE"
            fi
            printf 'contract %s\n' "${7#"$task_id"}" >> "$CAPTURE"
            printf 'deadline %s\n' "${8:-missing}" >> "$CAPTURE"
            printf 'reuse checkpoint %s\n' "${OCTOPUS_TANGLE_REUSE_CHECKPOINT:-true}" >> "$CAPTURE"
        fi
        mkdir -p src
        if attempt_dies "$agent" "$task_id" "$spawned"; then
            printf 'partial by %s\n' "$agent" >> src/scopes.ts
            if [[ "$SCENARIO" == healthy-failure || "$SCENARIO" == unrelated-quota ]]; then
                write_result "$agent" "$task_id" "FAILED (exit code: 1)"
                printf '1\n' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
            elif [[ "$SCENARIO" == ordinary-75 ]]; then
                write_result "$agent" "$task_id" "FAILED (exit code: 75)"
                printf '75\n' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
            else
                [[ "$agent" != claude-sonnet ]] || kill_provider claude
                write_result "$agent" "$task_id" "FAILED - QUOTA OR AUTH ERROR (exit code: 75)"
                printf '75\n' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
            fi
        else
            [[ "$task_id" != *-0 ]] || printf 'finished by %s\n' "$agent" >> src/scopes.ts
            write_result "$agent" "$task_id" "SUCCESS"
            printf '0\n' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
        fi
        if [[ "$spawned" -eq 1 ]]; then
            case "$SCENARIO" in
                circuit) kill_provider circuit ;;
                quota|replacement-*|codex-only|boundary|unrelated-quota|ordinary-75|deadline) kill_provider quota ;;
                legacy-fast) kill_provider claude ;;
            esac
        fi
        printf '12345\n'
    }

    local rc=0 result results=""
    tangle_develop "Implement the two-part plan." >/dev/null 2>&1 || rc=$?
    printf 'rc=%s\n' "$rc"
    sed -E 's/tangle-[^ ]*-([0-9]+) /task\1 /' "$CAPTURE"
    cat src/scopes.ts
    for result in "$RESULTS_DIR"/*-tangle-*.md; do
        [[ -f "$result" ]] || continue
        results+=" $(basename "$result" | sed -E 's/-tangle-.*-([0-9]+)\.md$/-task\1/')"
    done
    printf 'results:%s\n' "$results"
    case "$SCENARIO" in
        replacement-unavailable|replacement-refused|replacement-uncertain|replacement-alias)
            printf 'reported-status:%s\n' "$(cat "$CAPTURE.failure-status" 2>/dev/null || true)"
            ;;
    esac
)

run_retry() (
    local name="$1"
    SCENARIO="$2"
    load_fixture "$TEST_TMP_DIR/running-fallback-$name" ""
    OCTOPUS_TANGLE_RETRY_SWITCH_PROVIDER="${3:-false}"

    is_provider_locked() { return 1; }
    search_similar_errors() { printf '0\n'; }
    flag_repeat_error() { :; }
    should_use_agent_teams() { return 1; }

    spawn_agent_capture_pid() {
        local agent="$1" task_id="$3" provider
        cat >/dev/null || true
        printf 'attempt %s %s\n' "$task_id" "$agent" >> "$CAPTURE"
        provider="$(octo_agent_spec_provider "$agent")"
        is_provider_available "$provider" || return 1
        octo_quota_is_dead "$provider" && return 1
        printf '0\n' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
        printf '12345\n'
    }

    write_result codex tangle-fixture-0 "FAILED - QUOTA OR AUTH ERROR (exit code: 75)"
    [[ "$SCENARIO" == healthy ]] || kill_provider quota
    FAILED_SUBTASKS="result:$RESULTS_DIR/codex-tangle-fixture-0.md"

    local rc=0
    retry_failed_subtasks fixture 1 >/dev/null 2>&1 || rc=$?
    printf 'rc=%s\n' "$rc"
    cat "$CAPTURE"
)

expect_output() {
    local title="$1" expected="$2" runner="$3"
    shift 3
    test_case "$title"
    local got
    got="$("$runner" "$@")"
    if [[ "$got" == "$expected" ]]; then
        test_pass
    else
        test_fail "expected:
$expected
got:
$got"
    fi
}

expect_output "codex is marked quota-dead while subtask 1 runs: it reruns on claude-sonnet over its partial edits" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex
spawned task1 codex|implementer
attempt task0 claude-sonnet
spawned task0 claude-sonnet|implementer
partial by codex
finished by claude-sonnet
results: claude-sonnet-task0 codex-task1" \
    run_develop quota quota

expect_output "codex's circuit opens while subtask 1 runs: it reruns on claude-sonnet over its partial edits" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex
spawned task1 codex|implementer
attempt task0 claude-sonnet
spawned task0 claude-sonnet|implementer
partial by codex
finished by claude-sonnet
results: claude-sonnet-task0 codex-task1" \
    run_develop circuit circuit

expect_output "a subtask that fails with codex still healthy is not moved" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex
spawned task1 codex|implementer
partial by codex
results: codex-task0 codex-task1" \
    run_develop healthy-failure healthy-failure

for scenario in unrelated-quota ordinary-75 deadline; do
    expect_output "a task is eligible for recovery only with provider-failure evidence and time left ($scenario)" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex
spawned task1 codex|implementer
partial by codex
results: codex-task0 codex-task1" \
        run_develop "$scenario" "$scenario"
done

expect_output "a replacement that becomes unavailable before spawn leaves the original failed result and marker" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex
spawned task1 codex|implementer
partial by codex
results: codex-task0 codex-task1
reported-status:75" \
    run_develop replacement-unavailable replacement-unavailable

expect_output "a confirmed prelaunch refusal restores the original failed result and marker" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex
spawned task1 codex|implementer
attempt task0 claude-sonnet
partial by codex
results: codex-task0 codex-task1
reported-status:75" \
    run_develop replacement-refused replacement-refused

expect_output "an uncertain replacement handoff still aborts without restoring an active result" \
"rc=1
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex
spawned task1 codex|implementer
attempt task0 claude-sonnet
partial by codex
results: codex-task1
reported-status:" \
    run_develop replacement-uncertain replacement-uncertain

expect_output "a prelaunch refusal cannot fall back to an alias of the original provider after quota clears" \
"rc=0
attempt task0 codex-standard
spawned task0 codex-standard|implementer
attempt task1 codex-standard
spawned task1 codex-standard|implementer
attempt task0 claude-sonnet
partial by codex-standard
results: codex-standard-task0 codex-standard-task1
reported-status:75" \
    run_develop replacement-alias replacement-alias

expect_output "a replacement retains the boundary and gets a new execution contract seat" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex
spawned task1 codex|implementer
attempt task0 claude-sonnet
spawned task0 claude-sonnet|implementer
boundary configured
contract :recovery-1-attempt-1
deadline 4102444800
reuse checkpoint false
partial by codex
finished by claude-sonnet
results: claude-sonnet-task0 codex-task1" \
    run_develop boundary boundary

expect_output "the legacy Claude fast executor recovers using the result written under its normalized identity" \
"rc=0
attempt task0 claude-opus-fast
spawned task0 claude-opus-fast|implementer
attempt task1 claude-opus-fast
spawned task1 claude-opus-fast|implementer
attempt task0 codex
spawned task0 codex|implementer
partial by claude-opus-fast
finished by codex
results: claude-opus-task1 codex-task0" \
    run_develop legacy-fast legacy-fast

expect_output "allowlist 'codex' has no replacement, so the failed subtask stays failed" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex
spawned task1 codex|implementer
partial by codex
results: codex-task0 codex-task1" \
    run_develop codex-only codex-only "codex"

expect_output "the replacement dies too: with no provider left the subtask stays failed" \
"rc=0
attempt task0 codex
spawned task0 codex|implementer
attempt task1 codex
spawned task1 codex|implementer
attempt task0 claude-sonnet
spawned task0 claude-sonnet|implementer
partial by codex
partial by claude-sonnet
results: claude-sonnet-task0 codex-task1" \
    run_develop replacement-dies replacement-dies

expect_output "a result-file loop retry does not switch a quota-dead provider by default" \
"rc=1
attempt tangle-fixture-retry1-0 codex" \
    run_retry retry-no-switch quota

expect_output "a loop retry of a quota-dead subtask switches providers when enabled" \
"rc=0
attempt tangle-fixture-retry1-0 claude-sonnet" \
    run_retry retry-quota quota true

expect_output "a loop retry with codex still healthy stays on codex" \
"rc=0
attempt tangle-fixture-retry1-0 codex" \
    run_retry retry-healthy healthy

test_summary
;;
*) printf 'Unknown C3b group: %s\n' "$group_name" >&2; exit 2 ;;
esac
