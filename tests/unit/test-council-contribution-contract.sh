#!/usr/bin/env bash
# Council contribution artifacts and plan context.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

council_contribution_contract_cases() {
    source "$PROJECT_ROOT/scripts/lib/council.sh"

    test_suite "Council contribution contract"

    FIXTURE_ROOT="$TEST_TMP_DIR/project"
    mkdir -p "$FIXTURE_ROOT/src"
    printf 'one\ntwo\nthree\n' > "$FIXTURE_ROOT/src/real.py"

    write_response() {
        local name="$1"
        shift
        printf '%s\n' "$@" > "$TEST_TMP_DIR/$name.md"
    }

    test_case "verdict parser accepts one exact final token"
    write_response exact "Review complete." "VERDICT: APPROVE"
    write_response lower "Review complete." "  verdict: block  "
    if [[ "$(council_response_verdict "$TEST_TMP_DIR/exact.md")" == "APPROVE" &&
          "$(council_response_verdict "$TEST_TMP_DIR/lower.md")" == "BLOCK" ]]; then
        test_pass
    else
        test_fail "exact verdicts were not recognized"
    fi

    test_case "conditional contradictory quoted and truncated verdicts fail closed"
    write_response conditional "VERDICT: APPROVE only after the vulnerability is fixed"
    write_response contradictory "VERDICT: APPROVE / BLOCK"
    write_response quoted "> VERDICT: APPROVE"
    write_response truncated "VERDICT: APP"
    if [[ "$(council_response_verdict "$TEST_TMP_DIR/conditional.md")" == "REVISE" &&
          "$(council_response_verdict "$TEST_TMP_DIR/contradictory.md")" == "REVISE" &&
          "$(council_response_verdict "$TEST_TMP_DIR/quoted.md")" == "REVISE" &&
          "$(council_response_verdict "$TEST_TMP_DIR/truncated.md")" == "REVISE" ]]; then
        test_pass
    else
        test_fail "ambiguous verdict text was accepted"
    fi

    test_case "repeated verdict declarations fail closed"
    write_response repeated "VERDICT: BLOCK" "VERDICT: APPROVE"
    if [[ "$(council_response_verdict "$TEST_TMP_DIR/repeated.md")" == "REVISE" ]]; then
        test_pass
    else
        test_fail "multiple verdict declarations were reduced to the last vote"
    fi

    test_case "a split double-seated provider is excluded from the approver set"
    split="$(council_compute_approving_providers 'agy codex codex' codex)"
    clean="$(council_compute_approving_providers 'agy codex codex' '')"
    if [[ "$split" == agy && "$clean" == 'agy codex' ]]; then
        test_pass
    else
        test_fail "approver set was not fail-safe: split=[$split] clean=[$clean]"
    fi

    test_case "first-person access failure remains blind despite citation-shaped text"
    {
        printf 'I cannot access the repository files in this environment.\n'
        printf 'The change at imaginary.py:999999 appears acceptable.\n'
        awk 'BEGIN { for (i = 0; i < 1800; i++) printf "x"; print "" }'
        printf 'VERDICT: APPROVE\n'
    } > "$TEST_TMP_DIR/fabricated.md"
    if council_response_is_blind "$TEST_TMP_DIR/fabricated.md"; then
        test_pass
    else
        test_fail "fabricated citation overrode an explicit access failure"
    fi

    test_case "evidence paths must exist inside the root and contain the cited line"
    write_response evidence \
        "Valid src/real.py:2; missing src/missing.py:1; excessive src/real.py:99; traversal ../outside.py:1." \
        "VERDICT: REVISE"
    evidence_json="$(council_response_evidence_paths_json "$TEST_TMP_DIR/evidence.md" "$FIXTURE_ROOT")"
    if jq -e 'length == 1 and .[0].path == "src/real.py" and .[0].line == 2' <<< "$evidence_json" >/dev/null; then
        test_pass
    else
        test_fail "invalid evidence survived validation: $evidence_json"
    fi

    test_case "contribution record carries artifact access evidence and validation state"
    artifact_digest=""
    if ! artifact_digest="$(council_artifact_digest "$FIXTURE_ROOT" "Review fixture")"; then
        test_fail "unable to compute council artifact digest"
    elif ! record="$(council_contribution_record_json "$TEST_TMP_DIR/evidence.md" "$FIXTURE_ROOT" "$artifact_digest")"; then
        test_fail "unable to build council contribution record"
    elif jq -e --arg digest "$artifact_digest" '
      .workspace_digest == $digest
      and (.artifact_digest | startswith("sha256:"))
      and .artifact_digest != $digest
      and (all(.evidence_paths[]; .content_digest | startswith("sha256:")))
      and .access_state == "evidence-validated"
      and .validation_result == "valid-grounded"
      and (.evidence_paths | length) == 1
      and .verdict == "REVISE"
    ' <<< "$record" >/dev/null; then
        test_pass
    else
        test_fail "contribution record is incomplete: $record"
    fi

    test_case "blind contribution cannot become valid through fabricated evidence"
    artifact_digest=""
    if ! artifact_digest="$(council_artifact_digest "$FIXTURE_ROOT" "Review fixture")"; then
        test_fail "unable to compute council artifact digest"
    elif ! record="$(council_contribution_record_json "$TEST_TMP_DIR/fabricated.md" "$FIXTURE_ROOT" "$artifact_digest")"; then
        test_fail "unable to build council contribution record"
    elif jq -e '
      .access_state == "failed"
      and .validation_result == "invalid-access"
      and (.evidence_paths | length) == 0
      and .verdict == "APPROVE"
    ' <<< "$record" >/dev/null; then
        test_pass
    else
        test_fail "blind contribution was accepted: $record"
    fi

    test_summary
}

# Fixture assignments are read by the sourced production functions.
# shellcheck disable=SC2034
council_context_guard_cases() {
    # Plan-mode context-file preflight guard.
    #
    # Plan-mode council seats have no file tools, so a task that NAMES a path to read
    # cannot be honored without --context-file (which inlines the bytes). The guard
    # surfaces that at dispatch: warn by default, fail closed under
    # OCTOPUS_COUNCIL_REQUIRE_CONTEXT=1 — but ONLY when the task references a real
    # path and no --context-file was given. Bare prose (or a context-file already
    # supplied) must pass silently.

    source "$PROJECT_ROOT/scripts/lib/council.sh"

    test_suite "Council plan-mode context guard"

    # Guarded runner: set inputs, call the guard, capture stderr + exit code without
    # set -e aborting on the intentional non-zero (strict-mode) exit.
    _run_guard() { # _run_guard <task> ; reads COUNCIL_CONTEXT_FILES + OCTOPUS_COUNCIL_REQUIRE_CONTEXT from env
        COUNCIL_TASK="$1"
        gerr=""; grc=0
        gerr="$(council_preflight_context_guard 2>&1 >/dev/null)" || grc=$?
    }

    test_case "warns (exit 0) when the task names an absolute path and no --context-file"
    COUNCIL_CONTEXT_FILES=(); unset OCTOPUS_COUNCIL_REQUIRE_CONTEXT
    _run_guard "Review the plan at /.todo/claude-octopus/123/phase-3-plan.md and vote."
    if [[ $grc -eq 0 && "$gerr" == *WARNING* && "$gerr" == *context-file* ]]; then test_pass; else test_fail "rc=$grc err=$gerr"; fi

    test_case "warns on a real ~/-rooted CP2 diff path"
    COUNCIL_CONTEXT_FILES=(); unset OCTOPUS_COUNCIL_REQUIRE_CONTEXT
    _run_guard "Review ~/.claude-octopus/issues/123/review-diff.txt; do not guess."
    if [[ $grc -eq 0 && "$gerr" == *WARNING* ]]; then test_pass; else test_fail "rc=$grc err=$gerr"; fi

    test_case "fails closed (exit 2) under OCTOPUS_COUNCIL_REQUIRE_CONTEXT=1"
    COUNCIL_CONTEXT_FILES=(); OCTOPUS_COUNCIL_REQUIRE_CONTEXT=1
    _run_guard "Review the plan at /.todo/claude-octopus/123/phase-3-plan.md and vote."
    unset OCTOPUS_COUNCIL_REQUIRE_CONTEXT
    if [[ $grc -eq 2 && "$gerr" == *context-file* ]]; then test_pass; else test_fail "rc=$grc err=$gerr"; fi

    test_case "silent when --context-file is already supplied (even with a path in the task)"
    COUNCIL_CONTEXT_FILES=("/some/plan.md"); unset OCTOPUS_COUNCIL_REQUIRE_CONTEXT
    _run_guard "Review the plan at /.todo/claude-octopus/123/phase-3-plan.md and vote."
    if [[ $grc -eq 0 && -z "$gerr" ]]; then test_pass; else test_fail "rc=$grc err=$gerr"; fi

    test_case "silent on a pure-prose task with no path"
    COUNCIL_CONTEXT_FILES=(); unset OCTOPUS_COUNCIL_REQUIRE_CONTEXT
    _run_guard "Decide whether we should use Redis or Memcached for session storage."
    if [[ $grc -eq 0 && -z "$gerr" ]]; then test_pass; else test_fail "rc=$grc err=$gerr"; fi

    test_case "silent on a bare filename mentioned in prose (no leading path)"
    COUNCIL_CONTEXT_FILES=(); unset OCTOPUS_COUNCIL_REQUIRE_CONTEXT
    _run_guard "The diff moves a dep in package.json from deps to devDeps; is that safe?"
    if [[ $grc -eq 0 && -z "$gerr" ]]; then test_pass; else test_fail "rc=$grc err=$gerr"; fi

    test_case "fail-closed still passes a no-path prose task"
    COUNCIL_CONTEXT_FILES=(); OCTOPUS_COUNCIL_REQUIRE_CONTEXT=1
    _run_guard "Decide whether to adopt feature flags for the rollout."
    unset OCTOPUS_COUNCIL_REQUIRE_CONTEXT
    if [[ $grc -eq 0 && -z "$gerr" ]]; then test_pass; else test_fail "rc=$grc err=$gerr"; fi

    test_case "strict mode rejects double-quoted, single-quoted, and backtick paths"
    COUNCIL_CONTEXT_FILES=(); OCTOPUS_COUNCIL_REQUIRE_CONTEXT=1
    quote_failures=""
    for task in 'Review "/tmp/plan.md"' "Review '/tmp/plan.md'" 'Review `/tmp/plan.md`'; do
        _run_guard "$task"
        if [[ $grc -ne 2 || "$gerr" != *context-file* ]]; then
            quote_failures+=" [$task: rc=$grc]"
        fi
    done
    unset OCTOPUS_COUNCIL_REQUIRE_CONTEXT
    if [[ -z "$quote_failures" ]]; then test_pass; else test_fail "$quote_failures"; fi

    test_case "strict dispatch exits 2 before the advice phase"
    advice_marker="$TEST_TMP_DIR/context-guard-advice"
    dispatch_rc=0
    dispatch_err="$(
    # Exercise the real parser and run implementation; stub only setup I/O and
    # provider work so a missing guard cannot make a live provider call.
    council_create_run_dir() { COUNCIL_RUN_DIR="$TEST_TMP_DIR"; }
    council_build_roster() { :; }
    council_write_config_json() { :; }
    council_write_research_artifact() { :; }
    council_check_cost_cap() { return 0; }
    council_run_advice_phase() { : > "$advice_marker"; COUNCIL_QUORUM_MET=false; }
    council_append_corpus_artifacts() { :; }
    council_write_summary_json() { :; }
    council_print_run_warnings() { :; }
    DRY_RUN=false
    OCTOPUS_COUNCIL_REQUIRE_CONTEXT=1
    _council_run_impl --goal plan --benchmark off 'Review /tmp/plan.md' 2>&1 >/dev/null
)" || dispatch_rc=$?
    if [[ $dispatch_rc -eq 2 && ! -e "$advice_marker" && "$dispatch_err" == *context-file* ]]; then
        test_pass
    else
        test_fail "rc=$dispatch_rc advice=$([[ -e "$advice_marker" ]] && printf called || printf skipped) err=$dispatch_err"
    fi

    test_summary
}

run_isolated_test_groups --supervised council_contribution_contract_cases council_context_guard_cases
