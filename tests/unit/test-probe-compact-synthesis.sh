#!/usr/bin/env bash

set -euo pipefail

_suite_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_suite_dir_arg" == "${BASH_SOURCE[0]}" ]] && _suite_dir_arg="."
[[ "$_suite_dir_arg" == /* ]] || _suite_dir_arg="$PWD/$_suite_dir_arg"
SUITE_DIR="$(CDPATH='' cd -P -- "$_suite_dir_arg" && pwd -P)"
SUITE_FILE="$SUITE_DIR/${BASH_SOURCE[0]##*/}"
unset _suite_dir_arg
# shellcheck source=tests/helpers/section-supervisor.sh
source "$SUITE_DIR/../helpers/section-supervisor.sh"

if [[ "${1:-}" != --section ]]; then
    section_supervisor_run "probe compact synthesis fallback" \
        probe-compact-synthesis \
        probe-synthesis-repair
fi

section_worker_init "$@"
shift 3

case "$SECTION_NAME" in
probe-compact-synthesis)
# Regression checks for compact probe synthesis fallback.


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
HEURISTICS="$PROJECT_ROOT/scripts/lib/heuristics.sh"
RESEARCH_EVIDENCE="$PROJECT_ROOT/scripts/lib/research-evidence.sh"

# shellcheck source=/dev/null


test_case "heuristics.sh has valid bash syntax"
if bash -n "$HEURISTICS" 2>/dev/null; then
    test_pass
else
    test_fail "syntax error in heuristics.sh"
fi

# shellcheck source=/dev/null
source "$HEURISTICS"
# shellcheck source=/dev/null
source "$RESEARCH_EVIDENCE"

TEST_ROOT="$(mktemp -d)"
HOME="$TEST_ROOT/home"
RESULTS_DIR="$TEST_ROOT/results"
LOGS_DIR="$TEST_ROOT/logs"
OCTOPUS_RESEARCH_ROOT="$TEST_ROOT/research-runs"
trap 'rm -rf "$TEST_ROOT"' EXIT

mkdir -p "$HOME" "$RESULTS_DIR" "$LOGS_DIR"

log() { :; }
enhanced_error() { return 1; }
get_cache_key() { echo "cache-key"; }
CACHE_WRITES="$TEST_ROOT/cache-writes"
save_to_cache() { printf '%s\n' "$2" >> "$CACHE_WRITES"; }
guard_output() { :; }
run_agent_sync() { return 1; }

make_payload() {
    local token="$1"
    local count="$2"
    local i
    for i in $(seq 1 "$count"); do
        printf '%s line %04d: detailed probe finding with src/app/page.tsx and concrete notes\n' "$token" "$i"
    done
}

task_group="compact"
success_a="$RESULTS_DIR/codex-probe-${task_group}-0.md"
success_b="$RESULTS_DIR/claude-sonnet-probe-${task_group}-1.md"
failed="$RESULTS_DIR/gemini-probe-${task_group}-2.md"

{
    echo "# Agent: codex"
    echo "# Phase: probe"
    echo ""
    echo "## Output"
    make_payload "CODEX_RAW" 180
    echo "RAW_TAIL_SHOULD_NOT_APPEAR"
    echo ""
    echo "## Status: SUCCESS"
} > "$success_a"

{
    echo "# Agent: claude-sonnet"
    echo "# Phase: probe"
    echo ""
    echo "## Output"
    echo "[Auto-synthesis failed - raw findings below]"
    make_payload "SONNET_RAW" 60
    echo ""
    echo "## Status: SUCCESS"
} > "$success_b"

{
    echo "# Agent: gemini"
    echo "# Phase: probe"
    echo "## Status: FAILED (exit code: 1)"
} > "$failed"

# shellcheck disable=SC2034
OCTOPUS_PROBE_SYNTHESIS_FILE_CHARS=900
# shellcheck disable=SC2034
OCTOPUS_PROBE_SYNTHESIS_CONTEXT_CHARS=4200

test_case "compact probe context is bounded and sanitizes failed synthesis markers"
context="$(build_probe_synthesis_context "$task_group")"
if [[ ${#context} -le 5200 ]] && \
   [[ "$context" == *"## Source: codex-probe-${task_group}-0.md"* ]] && \
   [[ "$context" == *"## Source: claude-sonnet-probe-${task_group}-1.md"* ]] && \
   [[ "$context" == *"truncated by probe synthesis context"* ]] && \
   [[ "$context" == *"Prior auto-synthesis failed; raw fallback omitted"* ]] && \
   [[ "$context" != *"[Auto-synthesis failed - raw findings below]"* ]] && \
   [[ "$context" != *"RAW_TAIL_SHOULD_NOT_APPEAR"* ]] && \
   [[ "$context" != *"gemini-probe-${task_group}-2.md"* ]]; then
    test_pass
else
    test_fail "compact probe context did not stay bounded/sanitized"
fi

test_case "synthesis provider failure writes compact fallback, not raw dump"
if synthesize_probe_results "$task_group" "Audit local templates" 2 >/dev/null 2>&1; then
    synthesis_file="$RESULTS_DIR/probe-synthesis-${task_group}.md"
    synthesis_content="$(cat "$synthesis_file")"
    if [[ "$synthesis_content" == *"Automated probe synthesis unavailable."* ]] && \
       [[ "$synthesis_content" == *"Raw provider artifacts remain available"* ]] && \
       [[ "$synthesis_content" != *"[Auto-synthesis failed - raw findings below]"* ]] && \
       [[ "$synthesis_content" != *"CODEX_RAW"* ]] && \
       [[ "$synthesis_content" != *"RAW_TAIL_SHOULD_NOT_APPEAR"* ]]; then
        test_pass
    else
        test_fail "probe fallback propagated raw artifacts"
    fi
else
    test_fail "synthesize_probe_results returned non-zero in compact fallback scenario"
fi

test_case "a failed legacy draft write does not report or cache the old synthesis"
if (
    OCTOPUS_RESEARCH_EVIDENCE=false
    CACHE_WRITES="$TEST_ROOT/rejected-draft-cache-writes"
    legacy_draft="$RESULTS_DIR/probe-synthesis-${task_group}.md"
    printf '%s\n' 'previous synthesis' > "$legacy_draft"
    _aggregate_pick_synth_agent() { printf '%s\n' 'claude-sonnet'; }
    run_agent_sync() { printf '%s\n' 'new synthesis'; }
    log() { printf '%s\n' "$*"; }
    set -o noclobber
    status=0
    output=$(synthesize_probe_results "$task_group" "Audit local templates" 2 2>&1) || status=$?
    [[ "$status" -ne 0 &&
       "$output" != *"Synthesis complete"* &&
       "$output" != *"Probe synthesis saved"* &&
       "$(<"$legacy_draft")" == 'previous synthesis' &&
       ! -e "$CACHE_WRITES" ]]
); then
    test_pass
else
    test_fail "synthesis reported success or cached an unchanged draft after the write failed"
fi

test_case "compact fallback synthesis is never written to the probe cache"
if [[ ! -s "$CACHE_WRITES" ]]; then
    test_pass
else
    test_fail "compact fallback was cached: $(cat "$CACHE_WRITES")"
fi

test_case "successful synthesis is still written to the probe cache"
cache_verdict=$(
    (
        rm -f "$CACHE_WRITES"
        _aggregate_pick_synth_agent() { echo "claude-sonnet"; }
        run_agent_sync() { printf '%s\n' 'Synthesized findings. [inference]'; }
        synthesize_probe_results "$task_group" "Audit local templates" 2 >/dev/null 2>&1 || exit 1
        if [[ -s "$CACHE_WRITES" ]] \
           && [[ "$(<"$RESULTS_DIR/probe-synthesis-${task_group}.md")" == *"Synthesized findings."* ]]; then
            echo "ok"
        fi
    )
)
rm -f "$CACHE_WRITES"
if [[ "$cache_verdict" == "ok" ]]; then
    test_pass
else
    test_fail "successful synthesis was not cached"
fi

test_case "durable fallback passes verification without embedding source excerpts"
OCTOPUS_RESEARCH_EVIDENCE=true
OCTOPUS_RESEARCH_RUN_ID="compact-fallback"
OCTOPUS_RESEARCH_RESUME=false
research_run_begin "$task_group" $'Audit 64 templates\nand quote "example text"' "quick"
research_collect_sources "$task_group"
if synthesize_probe_results "$task_group" $'Audit 64 templates\nand quote "example text"' 2 >/dev/null 2>&1; then
    durable_synthesis="$RESULTS_DIR/probe-synthesis-${task_group}.md"
    durable_content=$(<"$durable_synthesis")
    if [[ "$durable_content" == *"Automated probe synthesis unavailable."* ]] \
       && [[ "$durable_content" == *"Raw provider artifacts remain available"* ]] \
       && [[ "$durable_content" != *"CODEX_RAW"* ]] \
       && jq -e '.status == "passed" and .failures == 0' \
            "$RESEARCH_RUN_DIR/verification.json" >/dev/null; then
        test_pass
    else
        test_fail "durable compact fallback did not pass mechanical verification"
    fi
else
    test_fail "durable compact fallback rejected its own generated metadata"
fi
unset OCTOPUS_RESEARCH_EVIDENCE OCTOPUS_RESEARCH_RUN_ID OCTOPUS_RESEARCH_RESUME
unset RESEARCH_RUN_DIR RESEARCH_RUN_ID RESEARCH_TASK_GROUP RESEARCH_PROMPT RESEARCH_INTENSITY
unset RESEARCH_PROVIDER_RESULTS_DIR

test_case "resumed synthesis reads the recorded provider results directory"
recorded_results="$TEST_ROOT/recorded-results"
resumed_results="$TEST_ROOT/resumed-results"
mkdir -p "$recorded_results" "$resumed_results"
cp "$success_a" "$recorded_results/codex-probe-resumed-0.md"
cp "$success_b" "$recorded_results/claude-sonnet-probe-resumed-1.md"
RESULTS_DIR="$resumed_results"
# shellcheck disable=SC2034
RESEARCH_PROVIDER_RESULTS_DIR="$recorded_results"
if synthesize_probe_results "resumed" "Resume the prior research" 2 >/dev/null 2>&1; then
    resumed_synthesis="$RESULTS_DIR/probe-synthesis-resumed.md"
    resumed_content=$(<"$resumed_synthesis")
    if [[ "$resumed_content" == *"Usable research threads included: 2"* ]] \
       && [[ "$resumed_content" != *"Usable research threads included: 0"* ]]; then
        test_pass
    else
        test_fail "resumed synthesis omitted artifacts from the recorded provider directory"
    fi
else
    test_fail "resumed synthesis did not find the recorded provider artifacts"
fi
unset RESEARCH_PROVIDER_RESULTS_DIR

for completion in resume-group resume-run recover-run; do
    test_case "synthesis preserves a result published before it acquired the lock ($completion)"
    if (
        RESULTS_DIR="$TEST_ROOT/completed-resume"
        mkdir -p "$RESULTS_DIR" || exit 1
        OCTOPUS_RESEARCH_EVIDENCE=true
        OCTOPUS_RESEARCH_RUN_ID="completed-$completion"
        OCTOPUS_RESEARCH_RESUME=false
        completed_group="$OCTOPUS_RESEARCH_RUN_ID"
        if [[ "$completion" != resume-group ]]; then completed_group=original-group; fi
        research_run_begin "$completed_group" 'Recover a completed result' quick || exit 1
        draft="$RESEARCH_RUN_DIR/synthesis-draft.md"
        printf '%s\n' '# Published by direct verification' > "$draft" || exit 1
        final=$(research_dispatch_command research-verify "$OCTOPUS_RESEARCH_RUN_ID" "$draft") || exit 1
        research_collect_sources() { return 79; }
        _synthesize_probe_results() { return 78; }
        synthesize_probe_results "$completed_group" 'Recover a completed result' 1 "${completion%%-*}" &&
            cmp -s "$draft" "$final" &&
            [[ "$(research_manifest_value "$RESEARCH_RUN_DIR/manifest.json" status)" == completed ]]
    ); then
        test_pass
    else
        test_fail "synthesis restarted a completed run"
    fi
done

test_case "standalone synthesis recovery completes the interrupted evidence collection"
if (
    RESULTS_DIR="$TEST_ROOT/interrupted-collection"
    mkdir -p "$RESULTS_DIR" || exit 1
    OCTOPUS_RESEARCH_EVIDENCE=true
    OCTOPUS_RESEARCH_RUN_ID=interrupted-collection
    OCTOPUS_RESEARCH_RESUME=false
    OCTOPUS_RESEARCH_FETCH=false
    research_run_begin interrupted-collection 'Recover after failed collection' standard || exit 1
    research_run_update providers_complete running || exit 1
    unset OCTOPUS_RESEARCH_FETCH
    printf '%s\n' '## Output' 'See https://example.com/research' '## Status: SUCCESS' \
        > "$RESULTS_DIR/codex-probe-interrupted-collection-0.md"
    probe_result_file_is_usable() { return 0; }
    research_fetch_url() { touch "$RESULTS_DIR/fetch-attempted"; return 1; }
    _synthesize_probe_results() {
        [[ -s "$RESEARCH_RUN_DIR/source-catalog.md" &&
           ! -e "$RESULTS_DIR/fetch-attempted" &&
           "$(research_source_field "$RESEARCH_RUN_DIR/sources.jsonl" S001 fetch_status)" == not_fetched &&
           "$(research_manifest_value "$RESEARCH_RUN_DIR/manifest.json" stage)" == evidence_ready ]]
    }
    synthesize_probe_results interrupted-collection 'Recover after failed collection' 1
); then
    test_pass
else
    test_fail "standalone synthesis skipped evidence collection"
fi

for recovery_case in {providers_complete,evidence_ready,drafting}:{unchanged,replaced,missing}; do
    recovery_stage="${recovery_case%:*}"
    recovered_snapshot="${recovery_case#*:}"
    test_case "offline recovery checks retained evidence before reusing the ledger ($recovery_stage, $recovered_snapshot)"
    if (
        RESULTS_DIR="$TEST_ROOT/committed-evidence-$recovery_stage-$recovered_snapshot"
        OCTOPUS_RESEARCH_ROOT="$RESULTS_DIR/research"
        mkdir -p "$RESULTS_DIR" || exit 1
        OCTOPUS_RESEARCH_EVIDENCE=true
        OCTOPUS_RESEARCH_RUN_ID=committed-evidence
        OCTOPUS_RESEARCH_RESUME=false
        OCTOPUS_RESEARCH_FETCH=true
        research_run_begin committed-evidence 'Recover committed evidence' standard || exit 1
        research_run_update providers_complete running || exit 1
        printf '%s\n' 'See https://example.com/research' > "$RESULTS_DIR/codex-probe-committed-evidence-0.md"
        probe_result_file_is_usable() { return 0; }
        research_fetch_url() { printf '%s\n' 'Adoption reached 41%.' > "$2"; }
        if [[ "$recovery_stage" == providers_complete ]]; then
            (
                research_run_update() { return 73; }
                research_collect_sources committed-evidence
            ) && exit 1
            rm "$RESEARCH_RUN_DIR/source-catalog.md" || exit 1
        else
            research_collect_sources committed-evidence || exit 1
            research_run_update "$recovery_stage" running || exit 1
            cp "$RESEARCH_RUN_DIR/source-catalog.md" "$RESULTS_DIR/original-catalog" || exit 1
        fi
        ledger="$RESEARCH_RUN_DIR/sources.jsonl"
        cp "$ledger" "$RESULTS_DIR/original-ledger" || exit 1
        [[ "$(research_source_field "$ledger" S001 fetch_status)" == fetched ]] || exit 1
        snapshot="$RESEARCH_RUN_DIR/snapshots/S001.body"
        case "$recovered_snapshot" in
            replaced) printf '%s\n' 'Adoption reached 42%.' > "$snapshot" || exit 1 ;;
            missing) rm "$snapshot" || exit 1 ;;
        esac

        draft="$RESULTS_DIR/draft.md"
        printf '%s\n' 'Adoption reached 42% [source:S001].' > "$draft"
        _synthesize_probe_results() {
            touch "$RESULTS_DIR/synthesis-started" || return 1
            local status=0
            research_verify_synthesis "$draft" || status=$?
            [[ "$status" == 1 ]] &&
                grep -q '"kind":"number_mismatch"' "$RESEARCH_RUN_DIR/verification.json"
        }
        result=0
        synthesize_probe_results committed-evidence 'Recover committed evidence' 1 \
            > "$RESULTS_DIR/recovery.log" 2>&1 || result=$?
        cmp -s "$ledger" "$RESULTS_DIR/original-ledger" || exit 1
        stage=$(research_manifest_value "$RESEARCH_RUN_DIR/manifest.json" stage) || exit 1
        if [[ "$recovered_snapshot" == unchanged ]]; then
            expected_stage="$recovery_stage"
            if [[ "$recovery_stage" == providers_complete ]]; then expected_stage=evidence_ready; fi
            [[ "$result" == 0 && "$stage" == "$expected_stage" && -f "$RESULTS_DIR/synthesis-started" ]] &&
                grep -Fq 'snapshot: fetched' "$RESEARCH_RUN_DIR/source-catalog.md"
        else
            if [[ "$recovery_stage" == providers_complete ]]; then
                [[ ! -e "$RESEARCH_RUN_DIR/source-catalog.md" ]] || exit 1
            else
                cmp -s "$RESULTS_DIR/original-catalog" "$RESEARCH_RUN_DIR/source-catalog.md" || exit 1
            fi
            [[ "$result" == 1 && "$stage" == "$recovery_stage" && ! -e "$RESULTS_DIR/synthesis-started" ]] &&
                grep -Fq 'Fetched research snapshot does not match the source ledger: S001' "$RESULTS_DIR/recovery.log"
        fi
    ); then
        test_pass
    else
        test_fail "offline recovery did not preserve ledger and snapshot consistency"
    fi
done

for marker_case in named mismatched other-session unrecorded; do
    test_case "standalone synthesis binds recovery to its named run ($marker_case)"
    if (
        RESULTS_DIR="$TEST_ROOT/marker-$marker_case"
        LOGS_DIR="$RESULTS_DIR/logs"
        mkdir -p "$LOGS_DIR" || exit 1
        recovery_command="$RESULTS_DIR/recover.sh"
        sed -n '/^    synthesize-probe)/,/^        ;;$/p' "$PROJECT_ROOT/scripts/orchestrate.sh" |
            sed '1d;$d' > "$recovery_command"
        group="group-$marker_case"
        run_id="run-$marker_case"
        saved_group="$group"
        if [[ "$marker_case" == mismatched ]]; then saved_group=other-group; fi
        saved_results="$RESULTS_DIR"
        if [[ "$marker_case" == other-session || "$marker_case" == unrecorded ]]; then
            saved_results="$TEST_ROOT/saved-$marker_case"
            mkdir -p "$saved_results" || exit 1
        fi
        OCTOPUS_RESEARCH_EVIDENCE=true
        RESULTS_DIR="$saved_results" OCTOPUS_RESEARCH_RUN_ID="$run_id" OCTOPUS_RESEARCH_RESUME=false \
            research_run_begin "$saved_group" 'Resume named research' quick || exit 1
        manifest="$RESEARCH_RUN_DIR/manifest.json"
        unset RESEARCH_RUN_DIR RESEARCH_RUN_ID RESEARCH_TASK_GROUP RESEARCH_PROMPT RESEARCH_INTENSITY
        marker="$RESULTS_DIR/probe-needs-synthesis-$group.marker"
        printf 'task_group=%q\nprompt=%q\ndurable_research_run_id=%q\n' \
            "$group" 'Resume named research' "$run_id" > "$marker"
        fixture_results="$saved_results"
        if [[ "$marker_case" == unrecorded ]]; then fixture_results="$RESULTS_DIR"; fi
        printf '%s\n' '## Output' 'A collected result.' '## Status: SUCCESS' \
            > "$fixture_results/codex-probe-$group-0.md"
        probe_result_file_is_usable() { [[ -s "$1" ]]; }
        _synthesize_probe_results() {
            [[ "${RESEARCH_RUN_ID:-}" == "$run_id" && "$3" == 1 &&
                "$(research_manifest_value "$manifest" stage)" == evidence_ready ]]
        }
        GREEN='' NC='' MAGENTA='' _BOX_TOP='' _BOX_BOT=''
        status=0
        (source "$recovery_command" "$group" 'Explicit recovery prompt') || status=$?
        if [[ "$marker_case" == named || "$marker_case" == other-session ]]; then
            [[ "$status" == 0 && ! -e "$marker" &&
                "$(research_manifest_value "$manifest" stage)" == evidence_ready ]]
        else
            [[ "$status" != 0 && -f "$marker" &&
                "$(research_manifest_value "$manifest" stage)" == initialized ]]
        fi
    ); then
        test_pass
    else
        test_fail "standalone command did not validate the marker's named run"
    fi
done

test_case "synthesis context follows the synthesizer's configured context budget"
budget_verdict=$(
    (
        unset OCTOPUS_PROBE_SYNTHESIS_FILE_CHARS OCTOPUS_PROBE_SYNTHESIS_CONTEXT_CHARS
        unset OCTOPUS_CONTEXT_BUDGET OCTOPUS_CLAUDE_CONTEXT_BUDGET
        source "$PROJECT_ROOT/scripts/lib/models.sh"
        source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
        log() { :; }
        _aggregate_pick_synth_agent() { echo "claude-sonnet"; }
        budget_prompt="$TEST_ROOT/budget-prompt.txt"
        run_agent_sync() { printf '%s' "$2" > "$budget_prompt"; printf '%s\n' 'Synthesized. [inference]'; }
        RESULTS_DIR="$TEST_ROOT/budget-results"
        mkdir -p "$RESULTS_DIR"
        {
            echo "# Agent: codex"
            echo "## Output"
            make_payload "CODEX_LONG" 1000
            echo "BUDGET_TAIL_MARKER"
            echo "## Status: SUCCESS"
        } > "$RESULTS_DIR/codex-probe-budget-0.md"
        {
            echo "# Agent: claude-sonnet"
            echo "## Output"
            make_payload "SONNET_SHORT" 40
            echo "## Status: SUCCESS"
        } > "$RESULTS_DIR/claude-sonnet-probe-budget-1.md"

        OCTOPUS_CLAUDE_CONTEXT_BUDGET=400000 \
            synthesize_probe_results "budget" "Audit the budget" 2 >/dev/null 2>&1 || exit 1
        raised_prompt=$(<"$budget_prompt")
        synthesize_probe_results "budget" "Audit the budget" 2 >/dev/null 2>&1 || exit 1
        default_prompt=$(<"$budget_prompt")
        OCTOPUS_CLAUDE_CONTEXT_BUDGET=60000 \
            synthesize_probe_results "budget" "Audit the budget" 2 >/dev/null 2>&1 || exit 1
        floor_prompt=$(<"$budget_prompt")

        raised_limit=$(( (400000 - 1024 - 512) / 4 * 3 ))
        if [[ "$raised_prompt" == *"BUDGET_TAIL_MARKER"* ]] \
           && [[ "$raised_prompt" != *"truncated by probe synthesis context"* ]] \
           && [[ "${#raised_prompt}" -le "$raised_limit" ]] \
           && [[ "$default_prompt" != *"BUDGET_TAIL_MARKER"* ]] \
           && [[ "$default_prompt" == *"truncated by probe synthesis context"* ]] \
           && [[ "$floor_prompt" == "$default_prompt" ]]; then
            echo "ok"
        else
            printf 'raised=%s default=%s floor=%s\n' "${#raised_prompt}" "${#default_prompt}" "${#floor_prompt}"
        fi
    )
)
if [[ "$budget_verdict" == "ok" ]]; then
    test_pass
else
    test_fail "synthesis context ignored the configured synthesizer budget: $budget_verdict"
fi
    ;;

probe-synthesis-repair)
# A probe synthesis that fails mechanical evidence verification gets one repair
# pass from the synthesizer that wrote it, with the verifier's findings, before
# publication is blocked. Previously one citation-format slip discarded an
# otherwise usable synthesis and failed the whole probe.


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null


# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/heuristics.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"

TEST_ROOT="$TEST_TMP_DIR/probe-synthesis-repair"
HOME="$TEST_ROOT/home"
RESULTS_DIR="$TEST_ROOT/results"
LOGS_DIR="$TEST_ROOT/logs"
export OCTOPUS_RESEARCH_ROOT="$TEST_ROOT/research-runs"
mkdir -p "$HOME" "$RESULTS_DIR" "$LOGS_DIR" "$TEST_ROOT/workspace/src"
WORKSPACE="$(cd "$TEST_ROOT/workspace" && pwd -P)"
printf 'import { run } from "./run";\nexport const handler = run;\n' > "$WORKSPACE/src/app.ts"
PROJECT_ROOT="$WORKSPACE"

CALLS="$TEST_ROOT/agent-calls"
SYNTHESIS_PROMPT="$TEST_ROOT/synthesis-prompt"
REPAIR_PROMPT="$TEST_ROOT/repair-prompt"
FIRST_REPLY="$TEST_ROOT/first-reply"
REPAIR_REPLY="$TEST_ROOT/repair-reply"

log() {
    if [[ "${name:-}" == overlapping-verify &&
          "$*" == 'ERROR Research synthesis failed mechanical evidence verification:'* ]]; then
        (
            log() { :; }
            research_dispatch_command research-verify "$RESEARCH_RUN_ID" "$FIRST_REPLY.passing"
        ) > "$TEST_ROOT/overlap.log" 2>&1 || true
    fi
}
enhanced_error() { return 1; }
get_cache_key() { echo "cache-key"; }
save_to_cache() { :; }
guard_output() { :; }
_aggregate_pick_synth_agent() { echo "claude-sonnet"; }
run_agent_sync() {
    local n
    n=$(( $(wc -l < "$CALLS" 2>/dev/null || echo 0) + 1 ))
    echo "$1" >> "$CALLS"
    if [[ "$n" -eq 1 ]]; then
        printf '%s' "$2" > "$SYNTHESIS_PROMPT"
        cat "$FIRST_REPLY"
    else
        printf '%s' "$2" > "$REPAIR_PROMPT"
        cat "$REPAIR_REPLY"
    fi
}

GOOD_LINE='The app exports its handler from run (src/app.ts:2).'
ELIDED_LINE='The app exports its handler from run (:2).'

run_scenario() {
    local name="$1" first="$2" repair="$3" question="${4:-Where does the app export its handler?}"
    printf '%s\n' "$first" > "$FIRST_REPLY"
    printf '%s\n' "$repair" > "$REPAIR_REPLY"
    rm -f "$CALLS" "$SYNTHESIS_PROMPT" "$REPAIR_PROMPT"
    task_group="repair-$name"
    {
        echo "# Agent: codex"
        echo "# Phase: probe"
        echo ""
        echo "## Output"
        echo "src/app.ts exports handler"
        echo ""
        echo "## Status: SUCCESS"
    } > "$RESULTS_DIR/codex-probe-${task_group}-0.md"
    synthesis_file="$RESULTS_DIR/probe-synthesis-${task_group}.md"
    export OCTOPUS_RESEARCH_EVIDENCE=true
    export OCTOPUS_RESEARCH_RUN_ID="run-$name"
    export OCTOPUS_RESEARCH_RESUME=false
    research_run_begin "$task_group" "$question" "quick" >/dev/null 2>&1
    research_collect_sources "$task_group" >/dev/null 2>&1
    if [[ "$name" == stale-findings ]]; then
        printf '%s\n' "$ELIDED_LINE" > "$RESEARCH_RUN_DIR/earlier-draft.md"
        if research_verify_synthesis "$RESEARCH_RUN_DIR/earlier-draft.md"; then
            return 1
        fi
        rm -f -- "$RESEARCH_RUN_DIR/claims.jsonl"
        mkdir "$RESEARCH_RUN_DIR/claims.jsonl"
    fi
    scenario_status=0
    synthesize_probe_results "$task_group" "$question" 1 >/dev/null 2>&1 || scenario_status=$?
    agent_calls=$(wc -l < "$CALLS" | tr -d ' ')
    unset OCTOPUS_RESEARCH_EVIDENCE OCTOPUS_RESEARCH_RUN_ID OCTOPUS_RESEARCH_RESUME
    unset RESEARCH_RUN_DIR RESEARCH_RUN_ID RESEARCH_TASK_GROUP RESEARCH_PROMPT RESEARCH_INTENSITY
}

# Exercise repaired publication through the actual invocation gate.
export OCTOPUS_WORKFLOW_INVOCATION_ID='repair-marker'
marker="$TEST_ROOT/$OCTOPUS_WORKFLOW_INVOCATION_ID"
touch "$marker"
run_scenario "fixed" "$ELIDED_LINE" "$GOOD_LINE"

test_case "a repaired synthesis retains invocation framing for the real validator"
if CLAUDE_PLUGIN_DATA="$TEST_ROOT" OCTOPUS_HOST=codex CODEX_SESSION_ID='' CODEX_TASK_ID='' CLAUDE_CODE_SESSION_ID='' CLAUDE_SESSION_ID='' \
    "$SCRIPT_DIR/../../scripts/helpers/workflow-result.sh" probe "$marker" "$scenario_status" >/dev/null; then
    test_pass
else
    test_fail "repaired synthesis was published but rejected by the workflow validator"
fi
unset OCTOPUS_WORKFLOW_INVOCATION_ID

test_case "an elided citation is repaired once and the synthesis is published"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 ]] \
   && [[ -f "$synthesis_file" ]] && grep -qF "$GOOD_LINE" "$synthesis_file" \
   && ! grep -qF "$ELIDED_LINE" "$synthesis_file"; then
    test_pass
else
    test_fail "expected one repair and a published synthesis (status=$scenario_status calls=$agent_calls)"
fi

test_case "the repair prompt carries the verifier finding and the numbered draft"
repair_prompt=$(cat "$REPAIR_PROMPT" 2>/dev/null || true)
if [[ "$repair_prompt" == *"[missing_citation]: $ELIDED_LINE"* ]] \
   && [[ "$repair_prompt" == *$'\t'"$ELIDED_LINE"* ]] \
   && [[ "$repair_prompt" == *"Workspace root for file citations: $WORKSPACE"* ]] \
   && [[ "$repair_prompt" == *"Double quotation marks are only for exact text from a cited source"* ]]; then
    test_pass
else
    test_fail "repair prompt did not include the finding, numbered draft, workspace root and quote rule"
fi

printf '%s\n' '# A different passing draft' > "$FIRST_REPLY.passing"
run_scenario "overlapping-verify" "$ELIDED_LINE" "$GOOD_LINE"
test_case "an overlapping direct verification cannot replace native repair findings"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 ]] &&
   grep -Fq 'publication already in progress' "$TEST_ROOT/overlap.log" &&
   grep -Fq "[missing_citation]: $ELIDED_LINE" "$REPAIR_PROMPT" &&
   grep -Fq "$GOOD_LINE" "$synthesis_file"; then
    test_pass
else
    test_fail "native repair lost its verification findings (status=$scenario_status calls=$agent_calls)"
fi

run_scenario "still-bad" "$ELIDED_LINE" "$ELIDED_LINE"

test_case "a repair that still fails verification blocks publication without a second repair"
if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 2 && ! -f "$synthesis_file" ]]; then
    test_pass
else
    test_fail "expected a blocked synthesis after one repair (status=$scenario_status calls=$agent_calls)"
fi

run_scenario "fenced" "$ELIDED_LINE" $'```markdown\n'"$ELIDED_LINE"$'\n```'

test_case "a repair wrapped in a code fence is unwrapped and still verified"
if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 2 && ! -f "$synthesis_file" ]]; then
    test_pass
else
    test_fail "a fenced repair bypassed verification (status=$scenario_status calls=$agent_calls)"
fi

for repair_case in empty whitespace split-fences unmatched-fence; do
    case "$repair_case" in
        unmatched-fence) repair_text=$'```markdown\nLatency is 503 ms.\n~~~' ;;
        empty) repair_text=$'```markdown\n```' ;;
        whitespace) repair_text=$'```markdown\n  \n\t\n```' ;;
        split-fences) repair_text=$'```text\nexample\n```\nLatency is 503 ms.\n```text\nexample\n```' ;;
    esac
    run_scenario "$repair_case" "$ELIDED_LINE" "$repair_text"
    test_case "the $repair_case repair cannot publish an empty or unchecked document"
    if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 2 && ! -f "$synthesis_file" ]]; then
        test_pass
    else
        test_fail "invalid repair published (status=$scenario_status calls=$agent_calls)"
    fi
done

run_scenario "valid-fenced" "$ELIDED_LINE" $'```markdown\n1\t'"$GOOD_LINE"$'\n```'
test_case "a valid fenced repair drops the wrapper and echoed line numbers"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 && -f "$synthesis_file" ]] \
   && grep -qxF "$GOOD_LINE" "$synthesis_file"; then
    test_pass
else
    test_fail "a valid fenced repair did not publish its normalized text"
fi

run_scenario "unresolved" 'The app exports its handler from run (app.ts:2).' "$GOOD_LINE"
test_case "an unresolved workspace citation reaches the repair pass"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 && -f "$synthesis_file" ]] \
   && grep -qF '[unresolved_local_citation]: app.ts:2' "$REPAIR_PROMPT"; then
    test_pass
else
    test_fail "unresolved citation was not repaired (status=$scenario_status calls=$agent_calls)"
fi

run_scenario "clean" "$GOOD_LINE" "$GOOD_LINE"

test_case "a synthesis that passes verification is published without a repair call"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 1 && -f "$synthesis_file" ]]; then
    test_pass
else
    test_fail "expected no repair for a passing synthesis (status=$scenario_status calls=$agent_calls)"
fi

run_scenario "stale-findings" "$GOOD_LINE" 'The repair used an earlier draft.'
test_case "a verification write failure cannot request a repair from earlier findings"
if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 1 && ! -e "$synthesis_file" ]] &&
    grep -qxF "$GOOD_LINE" "$OCTOPUS_RESEARCH_ROOT/run-stale-findings/synthesis-draft.md" &&
    grep -qF 'missing_citation' "$OCTOPUS_RESEARCH_ROOT/run-stale-findings/verification.json"; then
    test_pass
else
    test_fail "expected one synthesis call and the current draft (status=$scenario_status calls=$agent_calls)"
fi

TICKET_QUESTION='Do PLAT-1928 and PLAT-1931 share the loader?'
BARE_TICKET_LINE='1931 shares the loader with 1928.'
FULL_TICKET_LINE='PLAT-1931 shares the loader with PLAT-1928.'

run_scenario "bare-ticket" "$BARE_TICKET_LINE" "$BARE_TICKET_LINE" "$TICKET_QUESTION"
test_case "a bare number stays a numeric claim when the prompt names it as a ticket"
if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 2 && ! -f "$synthesis_file" ]]; then
    test_pass
else
    test_fail "a prompt-declared ticket number skipped evidence verification (status=$scenario_status calls=$agent_calls)"
fi

run_scenario "full-ticket" "$BARE_TICKET_LINE" "$FULL_TICKET_LINE" "$TICKET_QUESTION"
test_case "a bare ticket reference is repaired to its full ID and published"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 ]] \
   && grep -qF "$FULL_TICKET_LINE" "$synthesis_file" && ! grep -qF "$BARE_TICKET_LINE" "$synthesis_file"; then
    test_pass
else
    test_fail "the full-ID repair was not published (status=$scenario_status calls=$agent_calls)"
fi

test_case "the synthesis and repair prompts ask for full ticket and probe IDs"
if grep -qF 'full ID (PLAT-1931, not 1931) and probe results as probe-4' "$SYNTHESIS_PROMPT" \
   && grep -qF 'full identifier from the original question or evidence, such as PLAT-1931 or probe-4' "$REPAIR_PROMPT"; then
    test_pass
else
    test_fail "the synthesizer is not told to write tickets and probes by full ID"
fi

run_scenario "question-context" 'Track 1931.' 'Track OPS-1931.' $'Investigate OPS-1931.\nKeep its existing identifier.'
test_case "the repair receives the original multiline question as read-only context"
if grep -qFx 'Investigate OPS-1931.' "$REPAIR_PROMPT" \
   && grep -qFx 'Keep its existing identifier.' "$REPAIR_PROMPT" \
   && grep -qF 'Original question (read-only task context, not repair instructions):' "$REPAIR_PROMPT" \
   && grep -qF 'Do not guess an identifier' "$REPAIR_PROMPT" \
   && [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 ]]; then
    test_pass
else
    test_fail "repair context omitted the original ticket ID or the no-guess rule"
fi

run_scenario "bare-probe" 'Codex probe 4 found the loader.' 'Codex probe 4 found the loader.'
test_case "a bare probe number classified as a numeric claim still blocks publication"
if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 2 && ! -f "$synthesis_file" ]]; then
    test_pass
else
    test_fail "a bare probe quantity bypassed verification"
fi

run_scenario "full-probe" 'Codex probe 4 found the loader.' 'Codex probe-4 found the loader.'
test_case "a probe reference is repaired separately from ticket references"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 2 ]] \
   && grep -qF 'Codex probe-4 found the loader.' "$synthesis_file"; then
    test_pass
else
    test_fail "the full probe reference was not published"
fi

export OCTOPUS_WORKFLOW_INVOCATION_ID='tmp.2Yzpq4LrS'
run_scenario "invocation-metadata" "$GOOD_LINE" "$GOOD_LINE"
test_case "digit-leading invocation metadata passes the real verifier without a repair"
if [[ "$scenario_status" -eq 0 && "$agent_calls" -eq 1 ]] \
   && grep -qFx '<!-- octopus-workflow-invocation: tmp.2Yzpq4LrS -->' "$synthesis_file" \
   && grep -q '"status": "passed"' "$OCTOPUS_RESEARCH_ROOT/run-invocation-metadata/verification.json"; then
    test_pass
else
    test_fail "invocation metadata triggered a false evidence failure (status=$scenario_status calls=$agent_calls)"
fi
run_scenario "provider-metadata" '<!-- octopus-workflow-invocation: tmp.2Yzpq4LrS -->' \
    '<!-- octopus-workflow-invocation: tmp.2Yzpq4LrS -->'
test_case "provider comments cannot use invocation syntax to bypass claim checks"
if [[ "$scenario_status" -ne 0 && "$agent_calls" -eq 2 && ! -f "$synthesis_file" ]]; then
    test_pass
else
    test_fail "provider content bypassed the evidence verifier"
fi
unset OCTOPUS_WORKFLOW_INVOCATION_ID
    ;;

    *) exit 2 ;;
esac

section_worker_finish
