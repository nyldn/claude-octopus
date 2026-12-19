#!/usr/bin/env bash
# Wave 2 regression tests: Council parallelization & Review Round-1 short-circuit.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

council_parallel_perf_cases() {
    # shellcheck source=scripts/lib/council.sh
    source "$PROJECT_ROOT/scripts/lib/council.sh"

    test_suite "Wave 2 Council Parallelization"

    COUNCIL_FIXTURE=""
    COUNCIL_MAX_COST="5.00"
    COUNCIL_DEPTH="quick"
    COUNCIL_RESOLVED_MEMBERS=3
    COUNCIL_TASK="Evaluate caching architecture for low-latency reads."
    COUNCIL_ROSTER_JSON='[
      {"persona":"backend-architect","provider":"codex","provider_org":"openai","model":"gpt-5.3-codex","model_family":"gpt","seat":"member"},
      {"persona":"security-auditor","provider":"agy","provider_org":"google","model":"gemini-3-pro","model_family":"gemini","seat":"member"},
      {"persona":"strategy-analyst","provider":"claude","provider_org":"anthropic","model":"claude-sonnet-5","model_family":"claude","seat":"chair"}
    ]'
    OCTOPUS_COUNCIL_DEADLINE_SECS=0
    OCTOPUS_COUNCIL_REAP_GRACE_SECS=0
    unset OCTOPUS_COUNCIL_MAX_PARALLEL MAX_PARALLEL || true

    council_seat_timeout() { echo 10; }
    council_artifact_digest() { echo "digest-wave2"; }
    council_contribution_record_json() {
        local path="$1"
        if [[ -s "$path" ]]; then
            printf '{"validation_result":"valid-unverified","verdict":"APPROVE","grounding":{"status":"unverified"}}\n'
        else
            printf '{"validation_result":"invalid","verdict":null,"grounding":{"status":"missing"}}\n'
        fi
    }
    council_response_is_substantive() { [[ -s "$1" ]]; }
    council_response_has_verdict() { grep -q 'VERDICT: APPROVE' "$1" 2>/dev/null; }
    council_run_chair_fallback() { return 0; }

    # Stubbed 1-second seats finishing in reverse order (seat 2 < seat 1 < seat 0)
    # to verify deterministic index ordering under parallel execution.
    council_dispatch_member() {
        local persona
        persona="$(jq -r '.persona' <<< "$1")"
        case "$persona" in
            backend-architect) sleep 1.05 ;;
            security-auditor)  sleep 1.00 ;;
            strategy-analyst)  sleep 0.95 ;;
            *)                 sleep 1.00 ;;
        esac
        printf '## Review by %s\n\nDetailed independent assessment from %s.\n\nVERDICT: APPROVE\n' "$persona" "$persona"
    }

    test_case "OCTOPUS_COUNCIL_MAX_PARALLEL defaults to 4 and respects =1 serial override"
    local default_limit serial_limit
    default_limit="$(unset OCTOPUS_COUNCIL_MAX_PARALLEL MAX_PARALLEL; council_pool_global_limit)"
    serial_limit="$(OCTOPUS_COUNCIL_MAX_PARALLEL=1 council_pool_global_limit)"
    if [[ "$default_limit" == "4" && "$serial_limit" == "1" ]]; then
        test_pass
    else
        test_fail "expected default=4 and serial=1, got default=$default_limit serial=$serial_limit"
    fi

    test_case "3 stubbed 1s council seats finish in <2s in parallel mode with deterministic seat ordering"
    COUNCIL_RUN_DIR="$TEST_TMP_DIR/council-parallel"
    mkdir -p "$COUNCIL_RUN_DIR/responses" "$COUNCIL_RUN_DIR/stderr" "$COUNCIL_RUN_DIR/models"
    local t0 t1 parallel_ms
    t0="$(python3 -c 'import time; print(int(time.monotonic()*1000))')"
    council_run_advice_phase
    t1="$(python3 -c 'import time; print(int(time.monotonic()*1000))')"
    parallel_ms=$((t1 - t0))

    local seat_order file_order
    seat_order="$(jq -r '[.[] | "\(.index):\(.persona):\(.provider):\(.status)"] | join(",")' <<< "$COUNCIL_SEAT_RECORDS_JSON")"
    file_order="$(find "$COUNCIL_RUN_DIR/responses" -maxdepth 1 -name '*.md' -exec basename {} \; | sort | paste -sd ',' -)"

    if (( parallel_ms < 2000 )) \
        && [[ "$seat_order" == "0:backend-architect:codex:responded,1:security-auditor:agy:responded,2:strategy-analyst:claude:responded" ]] \
        && [[ "$file_order" == "00-backend-architect.md,01-security-auditor.md,02-strategy-analyst.md" ]] \
        && [[ "$COUNCIL_RESPONSES_RECEIVED" == "3" ]]; then
        test_pass
    else
        test_fail "parallel_ms=${parallel_ms}ms seat_order=${seat_order} file_order=${file_order} received=${COUNCIL_RESPONSES_RECEIVED}"
    fi

    test_case "OCTOPUS_COUNCIL_MAX_PARALLEL=1 preserves serial execution (>=3s) with identical ordering"
    COUNCIL_RUN_DIR="$TEST_TMP_DIR/council-serial"
    mkdir -p "$COUNCIL_RUN_DIR/responses" "$COUNCIL_RUN_DIR/stderr" "$COUNCIL_RUN_DIR/models"
    local s0 s1 serial_ms serial_order
    s0="$(python3 -c 'import time; print(int(time.monotonic()*1000))')"
    OCTOPUS_COUNCIL_MAX_PARALLEL=1 council_run_advice_phase
    s1="$(python3 -c 'import time; print(int(time.monotonic()*1000))')"
    serial_ms=$((s1 - s0))
    serial_order="$(jq -r '[.[] | "\(.index):\(.persona):\(.provider):\(.status)"] | join(",")' <<< "$COUNCIL_SEAT_RECORDS_JSON")"

    if (( serial_ms >= 3000 )) \
        && [[ "$serial_order" == "$seat_order" ]] \
        && [[ "$COUNCIL_RESPONSES_RECEIVED" == "3" ]]; then
        test_pass
    else
        test_fail "serial_ms=${serial_ms}ms serial_order=${serial_order} received=${COUNCIL_RESPONSES_RECEIVED}"
    fi

    test_summary
}

review_short_circuit_cases() {
    # shellcheck source=scripts/lib/review.sh
    source "$PROJECT_ROOT/scripts/lib/review.sh"

    test_suite "Wave 2 Review Round-1 Short-Circuit"

    local tmp="$TEST_TMP_DIR/review-sc"
    mkdir -p "$tmp/home" "$tmp/clean" "$tmp/forced"
    export HOME="$tmp/home"
    export TMPDIR="$tmp"
    DRY_RUN=false
    OCTOPUS_REVIEW_OPENAI_COMPAT_EMPTY_RETRY_MAX=0
    OCTOPUS_REVIEW_STALL_WINDOW=30
    OCTOPUS_REVIEW_POLL_SECS=1

    log() { printf '%s %s\n' "$1" "$2" >> "$tmp/review.log"; }
    check_codex_auth() { return 0; }
    fleet_dispatch_begin() { :; }
    fleet_dispatch_end() { :; }
    parse_review_md() { REVIEW_ALWAYS_CHECK=""; REVIEW_STYLE_RULES=""; REVIEW_SKIP_PATTERNS=""; }
    build_review_fleet() {
        printf '%s\n' \
            "codex:implementation-logic-reviewer:logic" \
            "agy:implementation-security-reviewer:security"
    }
    review_collect_diff() {
        printf 'diff --git a/app.js b/app.js\n--- a/app.js\n+++ b/app.js\n@@ -1 +1 @@\n-const x = 1;\n+const x = 2;\n'
    }
    spawn_agent_capture_pid() {
        local agent_type="$1" task_id="$3" role="$4"
        local result_file="${RESULTS_DIR}/$(octo_agent_spec_slug "$agent_type")-${task_id}.md"
        printf '%s:%s\n' "$agent_type" "$role" >> "$tmp/round1-calls"
        printf '## Output\n{"findings":[]}\n## Status: SUCCESS\n' > "$result_file"
        printf '%s\n' "$$"
    }
    review_supervise_round1() { :; }
    review_run_agent_sync_progress() {
        local role="$3"
        printf '%s\n' "$role" >> "$tmp/downstream-calls"
        printf '{"findings":[]}\n'
    }
    review_verifier_input_budget() { echo 65536; }
    octo_proof_enabled() { return 0; }
    octo_proof_init() {
        local pd="$RESULTS_DIR/proof"
        mkdir -p "$pd"
        printf '%s\n' "$pd"
    }
    octo_proof_event() { :; }
    octo_proof_artifact() { :; }
    octo_proof_claim() { :; }
    octo_proof_capture_provider_status() { :; }
    octo_proof_finalize() { printf '%s\n' "$2" > "$tmp/verdict"; }
    print_provider_report() { :; }
    gh() { return 1; }
    git() { return 1; }

    test_case "clean Round 1 with 0 findings short-circuits Round 2/3 with 0 verification calls"
    RESULTS_DIR="$tmp/clean"
    rm -f "$tmp/review.log" "$tmp/round1-calls" "$tmp/downstream-calls" "$tmp/verdict"
    local rc=0
    unset OCTOPUS_REVIEW_FORCE_VERIFY || true
    review_run '{"publish":"never","history":"fresh","debate":"off"}' > "$tmp/clean.out" 2>&1 || rc=$?
    local downstream_count=0
    [[ -f "$tmp/downstream-calls" ]] && downstream_count="$(wc -l < "$tmp/downstream-calls" | tr -d ' ')"
    local findings_json
    findings_json="$(find "$RESULTS_DIR" -maxdepth 1 -name 'review-findings-*.json' -print -quit)"

    if [[ "$rc" -eq 0 ]] \
        && [[ "$downstream_count" == "0" ]] \
        && [[ -n "$findings_json" ]] \
        && jq -e '.findings == [] and (.warning // "") == ""' "$findings_json" >/dev/null \
        && [[ "$(cat "$tmp/verdict" 2>/dev/null || true)" == "pass" ]] \
        && grep -qi 'short-circuit' "$tmp/review.log"; then
        test_pass
    else
        test_fail "rc=$rc downstream_count=$downstream_count verdict=$(cat "$tmp/verdict" 2>/dev/null || true) log=$(cat "$tmp/review.log" 2>/dev/null || true)"
    fi

    test_case "OCTOPUS_REVIEW_FORCE_VERIFY=true bypasses short-circuit and runs Round 2 verification"
    RESULTS_DIR="$tmp/forced"
    rm -f "$tmp/review.log" "$tmp/round1-calls" "$tmp/downstream-calls" "$tmp/verdict"
    rc=0
    OCTOPUS_REVIEW_FORCE_VERIFY=true review_run '{"publish":"never","history":"fresh","debate":"off"}' > "$tmp/forced.out" 2>&1 || rc=$?
    local calls=""
    [[ -f "$tmp/downstream-calls" ]] && calls="$(cat "$tmp/downstream-calls")"
    findings_json="$(find "$RESULTS_DIR" -maxdepth 1 -name 'review-findings-*.json' -print -quit)"

    if [[ "$rc" -eq 0 ]] \
        && grep -qx 'implementation-verifier' "$tmp/downstream-calls" 2>/dev/null \
        && [[ -n "$findings_json" ]] \
        && jq -e '.findings == [] and (.warning // "") == ""' "$findings_json" >/dev/null \
        && [[ "$(cat "$tmp/verdict" 2>/dev/null || true)" == "pass" ]]; then
        test_pass
    else
        test_fail "rc=$rc calls=$calls verdict=$(cat "$tmp/verdict" 2>/dev/null || true) out=$(cat "$tmp/forced.out" 2>/dev/null || true)"
    fi

    test_summary
}

run_isolated_test_groups --supervised council_parallel_perf_cases review_short_circuit_cases
