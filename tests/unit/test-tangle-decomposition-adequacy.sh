#!/usr/bin/env bash
# Fixture variables are consumed by sourced runtime code.
# shellcheck disable=SC2034
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'tangle-decomposition-adequacy
        dependency-wbs
        tangle-adequacy-json-v1
        tangle-decomposition-json-v1
        tangle-decomposition-normalization
        tangle-explicit-new-scopes
        tangle-file-coverage
        tangle-memory-keeper-decomposition
        tangle-overlap-consolidation
        tangle-reconsideration-json-v1
        tangle-subtask-context' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
tangle-decomposition-adequacy)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "tangle decomposition adequacy"
export OCTOPUS_TANGLE_CODE_REVIEW=false
source "$PROJECT_ROOT/scripts/lib/testing.sh"
# shellcheck source=/dev/null
source "$WORKFLOWS"

CYAN=""; GREEN=""; MAGENTA=""; NC=""
TMUX_MODE=false
DRY_RUN=false
SUPPORTS_PARALLEL_FILE_SAFETY=false
RESULTS_DIR="$TEST_TMP_DIR/results"
WORKSPACE_DIR="$RESULTS_DIR/workspace"
mkdir -p "$WORKSPACE_DIR/.octo/agents"
boundary_probe_status=0

SCENARIO_FILE="$RESULTS_DIR/scenario"
ADEQUACY_COUNT_FILE="$RESULTS_DIR/adequacy-count"
REDECOMPOSE_COUNT_FILE="$RESULTS_DIR/redecompose-count"
RECONSIDER_COUNT_FILE="$RESULTS_DIR/reconsider-count"
RECONSIDER_ATTEMPTS_FILE="$RESULTS_DIR/reconsider-attempts"
SPAWN_FILE="$RESULTS_DIR/spawns"
DECOMPOSE_PROMPT_FILE="$RESULTS_DIR/decompose-prompt"
REDECOMPOSE_PROMPT_FILE="$RESULTS_DIR/redecompose-prompt"
RECONSIDER_PROMPT_FILE="$RESULTS_DIR/reconsider-prompt"
ADEQUACY_PROMPT_FILE="$RESULTS_DIR/adequacy-prompt"
LOG_FILE="$RESULTS_DIR/tangle.log"

log() { printf '%s %s\n' "${1:-}" "${2:-}" >> "$LOG_FILE"; }
octopus_phase_banner() { :; }
display_workflow_cost_estimate() { return 0; }
reset_provider_lockouts() { :; }
fleet_dispatch_begin() { :; }
fleet_dispatch_end() { :; }
octopus_tangle_execution_boundary_probe() { [[ "$boundary_probe_status" -eq 0 ]]; }
design_review_ceremony() {
    local out_var="${3:-}"
    if [[ -n "$out_var" ]]; then
        printf -v "$out_var" '%s' 'DESIGN_RESOLUTION_MARKER: create the externally observable deliverable, preserving reversible boundaries.'
    fi
}
validate_tangle_results() { return 0; }
tangle_contextual_review_gate() { return 0; }

get_role_agent() {
    case "$1" in
        code-reviewer) printf "%s\n" "codex-review" ;;
        implementer-heavy) printf "%s\n" "codex" ;;
        architect) printf "%s\n" "claude-opus" ;;
        *) printf "%s\n" "agy" ;;
    esac
}
_octopus_profile_route_json() { printf "%s\n" "null"; }

counter_next() {
    local file="$1" n=0
    [[ -f "$file" ]] && n=$(cat "$file")
    n=$((n + 1))
    printf '%s' "$n" > "$file"
    printf '%s\n' "$n"
}

run_agent_sync() {
    local supervised="${OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED:-}"
    local prompt="$2"
    local scenario
    scenario=$(cat "$SCENARIO_FILE")
    case "$supervised" in
        tangle-dispatch-watcher)
            printf '%s' "$prompt" > "$DECOMPOSE_PROMPT_FILE"
            if [[ "$scenario" == "no-parseable" ]]; then
                printf '%s\n' "I'll explore the repository structure first."
            elif [[ "$scenario" == "planner-reject" ]]; then
                printf '%s\n' '1. [CODING] Build requested application — Files: package.json — Creates: web/ — Task: Create the app and update package.json build scripts required to run it.'
            else
                printf '%s\n' '1. [CODING] Build requested application — Files: scripts/lib/workflows.sh — Task: Build the requested externally observable application.'
            fi
            ;;
        tangle-redecompose-validation)
            counter_next "$REDECOMPOSE_COUNT_FILE" >/dev/null
            printf '%s' "$prompt" > "$REDECOMPOSE_PROMPT_FILE"
            printf '%s\n' '1. [CODING] Create requested application — Reads: scripts/lib/ — Creates: web/package.json, web/src/main.tsx — Task: Materialize the requested externally observable application.'
            ;;
        tangle-decomposition-reconsideration)
            local reconsider_n
            reconsider_n=$(counter_next "$RECONSIDER_COUNT_FILE")
            printf '%s|%s|%s\n' "$1" "${4:-}" "${5:-}" >> "$RECONSIDER_ATTEMPTS_FILE"
            printf '%s' "$prompt" > "$RECONSIDER_PROMPT_FILE"
            if [[ "$scenario" == "reconsider-fallback" && "$reconsider_n" -eq 1 ]]; then
                printf '%s\n' "I'll ground-check the reviewer claims before deciding."
            elif [[ "$scenario" == "reconsider-empty-decisions" ]]; then
                cat <<'EOF'
{"schema_version":1,"decisions":[],"decomposition":{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Create requested application","reads":["scripts/lib/workflows.sh"],"files":["web/src/main.tsx"],"creates":["web/package.json"],"task":"Materialize the requested externally observable application and its runnable entry point."}]}}
EOF
            elif [[ "$scenario" == "reconsider-third-fallback" && "$reconsider_n" -le 2 ]]; then
                printf '%s\n' "I'll inspect the repo context before deciding."
            elif [[ "$scenario" == "reconsider-exhaust" ]]; then
                printf '%s\n' "I'll inspect the repo context before deciding."
            elif [[ "$scenario" == "planner-reject" ]]; then
                cat <<'EOF'
DECISIONS:
- REJECT MOVE_TO_READS: package.json — package.json must be modified to add the build/start scripts required by the requested app.
DECOMPOSITION:
1. [CODING] Build requested application — Files: package.json — Creates: web/ — Task: Create the app and modify package.json with the required build/start scripts.
EOF
            else
                cat <<'EOF'
DECISIONS:
- ACCEPT MOVE_TO_READS: scripts/lib/workflows.sh — the existing workflow is context only; the requested application belongs in a new web tree.
DECOMPOSITION:
1. [CODING] Create requested application — Reads: scripts/lib/workflows.sh — Creates: web/package.json, web/src/main.tsx — Task: Materialize the requested externally observable application.
EOF
            fi
            ;;
        tangle-decomposition-adequacy)
            local n
            n=$(counter_next "$ADEQUACY_COUNT_FILE")
            printf '%s' "$prompt" > "$ADEQUACY_PROMPT_FILE"
            case "$scenario" in
                second-fail)
                    printf '%s\n' 'VERDICT: FAIL' 'REASONS: scopes still cannot materialize the requested deliverable' 'SCOPE_REVIEW:' '- MOVE_TO_READS: scripts/lib/workflows.sh — context only'
                    ;;
                second-review-unusable)
                    if [[ "$n" -eq 1 ]]; then
                        printf '%s\n' 'VERDICT: FAIL' 'REASONS: scopes still cannot materialize the requested deliverable' 'SCOPE_REVIEW:' '- MOVE_TO_READS: scripts/lib/workflows.sh — context only'
                    else
                        printf '%s\n' 'The adequacy reviewer did not return a usable response.'
                    fi
                    ;;
                reconsider-empty-decisions)
                    if [[ "$n" -eq 1 ]]; then
                        printf '%s\n' 'VERDICT: FAIL' 'REASONS: decomposition omits the runnable entry point but current file scopes can be retained' 'SCOPE_REVIEW: NONE'
                    else
                        printf '%s\n' 'VERDICT: PASS' 'REASONS: reconsidered decomposition now materializes the runnable entry point' 'SCOPE_REVIEW: NONE'
                    fi
                    ;;
                adequacy-json-reconsideration)
                    if [[ "$n" -eq 1 ]]; then
                        printf '%s\n' '{"schema_version":1,"verdict":"fail","reasons":["existing workflow file is context-only and the app artifact is missing"],"scope_review":[{"action":"move_to_reads","path":"scripts/lib/workflows.sh","reason":"context only; create the app in a new tree"}]}'
                    else
                        printf '%s\n' '{"schema_version":1,"verdict":"pass","reasons":["write scope is limited to the new application artifacts"]}'
                    fi
                    ;;
                adequacy-repair|reconsider-fallback|reconsider-third-fallback|reconsider-exhaust)
                    if [[ "$n" -eq 1 ]]; then
                        printf '%s\n' 'VERDICT: FAIL' 'REASONS: existing workflow file is context-only and the app artifact is missing' 'SCOPE_REVIEW:' '- MOVE_TO_READS: scripts/lib/workflows.sh — context only; create the app in a new tree'
                    else
                        printf '%s\n' 'VERDICT: PASS' 'REASONS: write scope is limited to the new application artifacts' 'SCOPE_REVIEW: NONE'
                    fi
                    ;;
                planner-reject)
                    if [[ "$n" -eq 1 ]]; then
                        printf '%s\n' 'VERDICT: FAIL' 'REASONS: package.json may only be context' 'SCOPE_REVIEW:' '- MOVE_TO_READS: package.json — verify whether a manifest edit is truly required'
                    elif [[ "$prompt" == *"REJECT MOVE_TO_READS: package.json"* ]]; then
                        printf '%s\n' 'VERDICT: PASS' 'REASONS: planner justified the package.json modification with a concrete build-script requirement' 'SCOPE_REVIEW: NONE'
                    else
                        printf '%s\n' 'VERDICT: FAIL' 'REASONS: planner rejection rationale was not supplied to second review' 'SCOPE_REVIEW:' '- MOVE_TO_READS: package.json — unresolved'
                    fi
                    ;;
                *)
                    printf '%s\n' 'VERDICT: PASS' 'REASONS: decomposition is adequate' 'SCOPE_REVIEW: NONE'
                    ;;
            esac
            ;;
        *)
            printf '%s\n' 'unexpected run_agent_sync call' >&2
            return 1
            ;;
    esac
}

spawn_agent_capture_pid() {
    local task_id="$3"
    printf '%s\n' "$task_id" >> "$SPAWN_FILE"
    printf '0\n' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
    printf '%s\n' "$$"
}

reset_scenario() {
    printf '%s' "$1" > "$SCENARIO_FILE"
    printf '0' > "$ADEQUACY_COUNT_FILE"
    printf '0' > "$REDECOMPOSE_COUNT_FILE"
    printf '0' > "$RECONSIDER_COUNT_FILE"
    : > "$RECONSIDER_ATTEMPTS_FILE"
    : > "$SPAWN_FILE"
    : > "$DECOMPOSE_PROMPT_FILE"
    : > "$REDECOMPOSE_PROMPT_FILE"
    : > "$RECONSIDER_PROMPT_FILE"
    : > "$ADEQUACY_PROMPT_FILE"
    : > "$LOG_FILE"
}

run_case() {
    local scenario="$1"
    reset_scenario "$scenario"
    tangle_develop 'Build the requested externally observable application with a usable entry point.' > "$RESULTS_DIR/${scenario}.out" 2>&1
}

load_reconsider_attempts() {
    local attempt
    attempts=()
    while IFS= read -r attempt; do
        attempts+=("$attempt")
    done < "$RECONSIDER_ATTEMPTS_FILE"
}

test_case "adequacy verdict parser accepts only explicit PASS"
if tangle_decomposition_adequacy_verdict $'VERDICT: PASS\nREASONS: ok' && ! tangle_decomposition_adequacy_verdict $'VERDICT: FAIL\nREASONS: no' && ! tangle_decomposition_adequacy_verdict 'looks good'; then
    test_pass
else
    test_fail "adequacy verdict parser did not fail closed"
fi

test_case "adequacy reasons parser preserves multiline reviewer guidance"
multiline=$'VERDICT: FAIL\n\nREASONS:\n- missing requested artifact\n- scope cannot contain deliverable'
reasons=$(tangle_decomposition_adequacy_reasons "$multiline")
if [[ "$reasons" == *"missing requested artifact"* ]] && [[ "$reasons" == *"scope cannot contain deliverable"* ]]; then
    test_pass
else
    test_fail "multiline adequacy reasons were lost: $reasons"
fi

test_case "reasoning subtasks require exactly one non-empty Task clause"
valid_reasoning='1. [REASONING] Review the implementation — Task: inspect the requested behavior.'
spaced_reasoning='1. [REASONING] Review the implementation —  Task: inspect the requested behavior.'
missing_task='1. [REASONING] Review the implementation — Reads: scripts/lib/workflows.sh'
empty_task='1. [REASONING] Review the implementation — Task:'
repeated_task='1. [REASONING] Review the implementation — Task: inspect it — Task: and report.'
if tangle_validate_subtask_task_clauses "$valid_reasoning" && \
   tangle_validate_subtask_task_clauses "$spaced_reasoning" && \
   ! tangle_validate_subtask_task_clauses "$missing_task" && \
   ! tangle_validate_subtask_task_clauses "$empty_task" && \
   ! tangle_validate_subtask_task_clauses "$repeated_task"; then
    test_pass
else
    test_fail "reasoning Task clause validation did not fail closed"
fi

test_case "initial decomposer receives design-review synthesis"
reset_scenario "adequacy-repair"
run_case "adequacy-repair"
if grep -q 'DESIGN_RESOLUTION_MARKER' "$DECOMPOSE_PROMPT_FILE"; then
    test_pass
else
    test_fail "design-review synthesis was not present in decomposition prompt"
fi

test_case "non-decomposition output triggers redecompose rather than repair"
run_case "no-parseable"
if [[ "$(cat "$REDECOMPOSE_COUNT_FILE")" -eq 1 ]] && grep -q "Previous non-usable output:" "$REDECOMPOSE_PROMPT_FILE" && ! grep -q "Reformatted subtasks:" "$RESULTS_DIR/no-parseable.out"; then
    test_pass
else
    test_fail "unparseable output was not routed through first-principles redecomposition"
fi

test_case "semantic FAIL triggers one planner reconsideration and then spawns"
run_case "adequacy-repair"
if [[ "$(cat "$ADEQUACY_COUNT_FILE")" -eq 2 ]] && [[ "$(cat "$RECONSIDER_COUNT_FILE")" -eq 1 ]] && [[ "$(cat "$REDECOMPOSE_COUNT_FILE")" -eq 0 ]] && [[ -s "$SPAWN_FILE" ]] && grep -q 'ACCEPT MOVE_TO_READS: scripts/lib/workflows.sh' "$RESULTS_DIR/adequacy-repair.out"; then
    test_pass
else
    test_fail "adequacy FAIL did not perform one bounded planner reconsideration before spawn"
fi

test_case "planner may reject reviewer scope advice with explicit rationale"
run_case "planner-reject"
if [[ "$(cat "$ADEQUACY_COUNT_FILE")" -eq 2 ]] && [[ "$(cat "$RECONSIDER_COUNT_FILE")" -eq 1 ]] && [[ -s "$SPAWN_FILE" ]] && grep -q 'REJECT MOVE_TO_READS: package.json' "$RESULTS_DIR/planner-reject.out" && grep -q 'REJECT MOVE_TO_READS: package.json' "$ADEQUACY_PROMPT_FILE"; then
    test_pass
else
    test_fail "planner rejection was not preserved as advisory adjudication for second review"
fi

test_case "planner reconsideration may materialize an empty decisions list when scope review is empty"
run_case "reconsider-empty-decisions"
if [[ "$(cat "$ADEQUACY_COUNT_FILE")" -eq 2 ]] && [[ "$(cat "$RECONSIDER_COUNT_FILE")" -eq 1 ]] && [[ -s "$SPAWN_FILE" ]]; then
    test_pass
else
    test_fail "empty-but-valid reconsideration decisions incorrectly aborted the implementation"
fi

test_case "JSON second adequacy review avoids the deprecated textual warning"
run_case "adequacy-json-reconsideration"
if [[ "$(cat "$ADEQUACY_COUNT_FILE")" -eq 2 ]] && [[ "$(cat "$RECONSIDER_COUNT_FILE")" -eq 1 ]] && [[ -s "$SPAWN_FILE" ]] && ! grep -q 'Deprecated Tangle textual adequacy compatibility path used' "$LOG_FILE"; then
    test_pass
else
    test_fail "JSON adequacy reconsideration re-entered the deprecated textual path"
fi

test_case "unusable planner reconsideration advances through configured fallback chain"
run_case "reconsider-fallback"
first_attempt=$(sed -n '1p' "$RECONSIDER_ATTEMPTS_FILE")
second_attempt=$(sed -n '2p' "$RECONSIDER_ATTEMPTS_FILE")
if [[ "$(cat "$ADEQUACY_COUNT_FILE")" -eq 2 ]] && [[ "$(cat "$RECONSIDER_COUNT_FILE")" -eq 2 ]] && [[ -s "$SPAWN_FILE" ]] && \
   [[ "$first_attempt" == "agy|researcher|tangle" ]] && [[ "$second_attempt" == "codex-review|researcher|tangle" ]] && \
   grep -q "Fallback chain 'default': agy failed (semantic-invalid); trying next candidate" "$LOG_FILE"; then
    test_pass
else
    test_fail "semantic planner fallback did not use the configured chain while preserving researcher/tangle semantics"
fi

test_case "two unusable planner responses advance from code-reviewer routing to implementer-heavy routing"
run_case "reconsider-third-fallback"
load_reconsider_attempts
if [[ "$(cat "$ADEQUACY_COUNT_FILE")" -eq 2 ]] && [[ "$(cat "$RECONSIDER_COUNT_FILE")" -eq 3 ]] && [[ -s "$SPAWN_FILE" ]] && \
   [[ "${attempts[0]:-}" == 'agy|researcher|tangle' ]] && \
   [[ "${attempts[1]:-}" == "codex-review|researcher|tangle" ]] && \
   [[ "${attempts[2]:-}" == "codex|researcher|tangle" ]] && \
   [[ "${#attempts[@]}" -eq 3 ]]; then
    test_pass
else
    test_fail "planner fallback did not advance through primary -> code-reviewer -> implementer-heavy routing"
fi

test_case "configured fallback chain exhausts through architect and aborts before spawn"
reset_scenario "reconsider-exhaust"
status=0
tangle_develop 'Build the requested externally observable application with a usable entry point.' > "$RESULTS_DIR/reconsider-exhaust.out" 2>&1 || status=$?
load_reconsider_attempts
if [[ "$status" -ne 0 ]] && [[ "$(cat "$RECONSIDER_COUNT_FILE")" -eq 4 ]] && [[ ! -s "$SPAWN_FILE" ]] && \
   [[ "${attempts[0]:-}" == 'agy|researcher|tangle' ]] && \
   [[ "${attempts[1]:-}" == "codex-review|researcher|tangle" ]] && \
   [[ "${attempts[2]:-}" == "codex|researcher|tangle" ]] && \
   [[ "${attempts[3]:-}" == "claude-opus|researcher|tangle" ]] && \
   grep -q "Fallback chain 'default' exhausted without a usable result" "$LOG_FILE"; then
    test_pass
else
    test_fail "configured fallback chain did not exhaust through architect before failing closed"
fi

test_case "second semantic FAIL aborts before implementation spawn"
reset_scenario "second-fail"
status=0
tangle_develop 'Build the requested externally observable application with a usable entry point.' > "$RESULTS_DIR/second-fail.out" 2>&1 || status=$?
if [[ "$status" -ne 0 ]] && [[ "$(cat "$ADEQUACY_COUNT_FILE")" -eq 2 ]] && [[ "$(cat "$RECONSIDER_COUNT_FILE")" -eq 1 ]] && [[ ! -s "$SPAWN_FILE" ]] && grep -q 'remains semantically inadequate' "$LOG_FILE"; then
    test_pass
else
    test_fail "second adequacy FAIL did not fail closed before spawn"
fi


test_case "adaptive mode continues after bounded reconsideration remains semantically imperfect"
export OCTOPUS_TANGLE_WRITE_SCOPE_MODE=adaptive
reset_scenario "second-fail"
adaptive_status=0
tangle_develop 'Build the requested externally observable application with a usable entry point.' > "$RESULTS_DIR/second-fail-adaptive.out" 2>&1 || adaptive_status=$?
unset OCTOPUS_TANGLE_WRITE_SCOPE_MODE
if [[ "$adaptive_status" -eq 0 ]] && [[ "$(cat "$ADEQUACY_COUNT_FILE")" -eq 2 ]] && [[ "$(cat "$RECONSIDER_COUNT_FILE")" -eq 1 ]] && [[ -s "$SPAWN_FILE" ]] && grep -q 'continuing in adaptive write-scope mode' "$LOG_FILE"; then
    test_pass
else
    test_fail "adaptive mode did not continue to implementation spawn after second semantic FAIL"
fi


test_case "adaptive mode fails closed when the second adequacy review is unusable"
export OCTOPUS_TANGLE_WRITE_SCOPE_MODE=adaptive
reset_scenario "second-review-unusable"
unusable_status=0
tangle_develop 'Build the requested externally observable application with a usable entry point.' > "$RESULTS_DIR/second-review-unusable.out" 2>&1 || unusable_status=$?
unset OCTOPUS_TANGLE_WRITE_SCOPE_MODE
if [[ "$unusable_status" -ne 0 ]] && [[ "$(cat "$RECONSIDER_COUNT_FILE")" -eq 1 ]] && [[ ! -s "$SPAWN_FILE" ]] && grep -q 'Second decomposition adequacy review did not complete' "$LOG_FILE"; then
    test_pass
else
    test_fail "adaptive mode continued after the second adequacy review failed to complete"
fi


test_case "adaptive mode fails closed before spawn without an execution boundary"
export OCTOPUS_TANGLE_WRITE_SCOPE_MODE=adaptive
export OCTOPUS_TANGLE_EXECUTION_BOUNDARY=true
boundary_probe_status=1
reset_scenario "second-fail"
boundary_status=0
tangle_develop 'Build the requested externally observable application with a usable entry point.' > "$RESULTS_DIR/second-fail-no-boundary.out" 2>&1 || boundary_status=$?
boundary_probe_status=0
unset OCTOPUS_TANGLE_WRITE_SCOPE_MODE
if [[ "$boundary_status" -eq 125 ]] && [[ ! -s "$SPAWN_FILE" ]] && grep -q 'no enforceable filesystem boundary is available' "$LOG_FILE" && [[ -z "${OCTOPUS_TANGLE_EXECUTION_BOUNDARY:-}" ]]; then
    test_pass
else
    test_fail "adaptive mode spawned or left the execution-boundary flag enabled without an enforceable boundary"
fi


test_case "duplicate Creates clauses are rejected"
duplicate_creates='1. [CODING] Build UI — Files: package.json — Creates: web/ — Creates: tmp/ — Task: build UI.'
if tangle_validate_parallel_write_scopes "$duplicate_creates" >/dev/null 2>&1; then
    test_fail "duplicate Creates clauses were accepted"
else
    test_pass
fi

test_case "adequacy response validator accepts structured PASS and FAIL but rejects prose"
if tangle_decomposition_adequacy_response_valid $'VERDICT: PASS\nREASONS: ok\nSCOPE_REVIEW: NONE' && \
   tangle_decomposition_adequacy_response_valid $'VERDICT: FAIL\nREASONS: scope issue\nSCOPE_REVIEW:\n- MOVE_TO_READS: foo — context only' && \
   ! tangle_decomposition_adequacy_response_valid $'VERDICT: PASS\nVERDICT: FAIL\nREASONS: contradictory\nSCOPE_REVIEW: NONE' && \
   ! tangle_decomposition_adequacy_response_valid 'looks fine'; then
    test_pass
else
    test_fail "adequacy response validator did not preserve PASS/FAIL semantics"
fi

test_summary
;;

dependency-wbs)
# Tests dependency-aware parallel WBS (v8.18.0)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Dependency-Aware Parallel WBS"

TEST_WORKSPACE="$TEST_TMP_DIR/workspace"

wbs_wave() {
    python3 -I -B - "$TEST_WORKSPACE/.octo/parallel/wbs.json" "$1" <<'PY_WAVE'
import json
import sys

with open(sys.argv[1]) as stream:
    packages = json.load(stream)["work_packages"]
print(next(package["wave"] for package in packages if package["id"] == sys.argv[2]))
PY_WAVE
}

setup_wbs_env() {
    rm -rf "$TEST_WORKSPACE"
    mkdir -p "$TEST_WORKSPACE/.octo/parallel"
}

cleanup_wbs_env() {
    rm -rf "$TEST_WORKSPACE"
}

# Helper: write a WBS file and run the dependency validation python script
run_dependency_validation() {
    local wbs_json="$1"
    echo "$wbs_json" > "$TEST_WORKSPACE/.octo/parallel/wbs.json"

    cd "$TEST_WORKSPACE/.octo/parallel" || return 1

    python3 -I -B - <<'DEPEOF'
import json, sys

with open('wbs.json') as f:
    wbs = json.load(f)

packages = wbs['work_packages']
ids = {wp['id'] for wp in packages}
deps = {wp['id']: wp.get('dependencies', []) for wp in packages}

errors = []
for wp_id, wp_deps in deps.items():
    for dep in wp_deps:
        if dep not in ids:
            errors.append(f"WP {wp_id} depends on unknown {dep}")

if errors:
    print("DEPENDENCY VALIDATION: FAILED")
    for e in errors:
        print(f"  ERROR: {e}")
    sys.exit(1)

WHITE, GRAY, BLACK = 0, 1, 2
color = {wp_id: WHITE for wp_id in ids}

def has_cycle(node, path):
    color[node] = GRAY
    for dep in deps[node]:
        if color[dep] == GRAY:
            cycle = path[path.index(dep):] + [dep]
            return cycle
        if color[dep] == WHITE:
            result = has_cycle(dep, path + [dep])
            if result:
                return result
    color[node] = BLACK
    return None

for wp_id in ids:
    if color[wp_id] == WHITE:
        cycle = has_cycle(wp_id, [wp_id])
        if cycle:
            print(f"DEPENDENCY VALIDATION: FAILED - Cycle detected: {' -> '.join(cycle)}")
            sys.exit(1)

waves = {}
def get_wave(wp_id):
    if wp_id in waves:
        return waves[wp_id]
    if not deps[wp_id]:
        waves[wp_id] = 1
        return 1
    max_dep_wave = max(get_wave(d) for d in deps[wp_id])
    waves[wp_id] = max_dep_wave + 1
    return waves[wp_id]

for wp_id in ids:
    get_wave(wp_id)

for wp in packages:
    wp['wave'] = waves[wp['id']]

with open('wbs.json', 'w') as f:
    json.dump(wbs, f, indent=2)

max_wave = max(waves.values())
print(f"DEPENDENCY VALIDATION: PASSED")
print(f"Waves assigned: {max_wave}")
for w in range(1, max_wave + 1):
    wave_wps = [wp_id for wp_id, wave in waves.items() if wave == w]
    print(f"  Wave {w}: {', '.join(wave_wps)}")
DEPEOF

    cd - > /dev/null || true
}

# ── Tests ──

test_no_dependencies_all_wave_1() {
    test_case "No dependencies: all WPs get wave 1 (backward compatible)"
    setup_wbs_env

    local output
    output=$(run_dependency_validation '{
      "task": "test",
      "work_packages": [
        {"id": "WP-1", "name": "A", "scope": "a", "expected_outputs": [], "dependencies": []},
        {"id": "WP-2", "name": "B", "scope": "b", "expected_outputs": [], "dependencies": []},
        {"id": "WP-3", "name": "C", "scope": "c", "expected_outputs": [], "dependencies": []}
      ]
    }')

    if echo "$output" | grep -q "PASSED" && echo "$output" | grep -q "Waves assigned: 1"; then
        test_pass
    else
        test_fail "Expected all wave 1: $output"
    fi
    cleanup_wbs_env
}

test_linear_dependencies() {
    test_case "Linear dependencies produce sequential waves"
    setup_wbs_env

    local output
    output=$(run_dependency_validation '{
      "task": "test",
      "work_packages": [
        {"id": "WP-1", "name": "A", "scope": "a", "expected_outputs": [], "dependencies": []},
        {"id": "WP-2", "name": "B", "scope": "b", "expected_outputs": [], "dependencies": ["WP-1"]},
        {"id": "WP-3", "name": "C", "scope": "c", "expected_outputs": [], "dependencies": ["WP-2"]}
      ]
    }')

    if echo "$output" | grep -q "PASSED" && echo "$output" | grep -q "Waves assigned: 3"; then
        test_pass
    else
        test_fail "Expected 3 waves: $output"
    fi
    cleanup_wbs_env
}

test_diamond_dependencies() {
    test_case "Diamond dependencies produce correct waves"
    setup_wbs_env

    local output
    output=$(run_dependency_validation '{
      "task": "test",
      "work_packages": [
        {"id": "WP-1", "name": "A", "scope": "a", "expected_outputs": [], "dependencies": []},
        {"id": "WP-2", "name": "B", "scope": "b", "expected_outputs": [], "dependencies": ["WP-1"]},
        {"id": "WP-3", "name": "C", "scope": "c", "expected_outputs": [], "dependencies": ["WP-1"]},
        {"id": "WP-4", "name": "D", "scope": "d", "expected_outputs": [], "dependencies": ["WP-2", "WP-3"]}
      ]
    }')

    if echo "$output" | grep -q "PASSED" && echo "$output" | grep -q "Waves assigned: 3"; then
        test_pass
    else
        test_fail "Expected 3 waves for diamond: $output"
    fi
    cleanup_wbs_env
}

test_cycle_detection() {
    test_case "Cycle detection catches circular dependencies"
    setup_wbs_env

    local output
    output=$(run_dependency_validation '{
      "task": "test",
      "work_packages": [
        {"id": "WP-1", "name": "A", "scope": "a", "expected_outputs": [], "dependencies": ["WP-2"]},
        {"id": "WP-2", "name": "B", "scope": "b", "expected_outputs": [], "dependencies": ["WP-1"]}
      ]
    }' 2>&1) || true

    if echo "$output" | grep -q "FAILED.*Cycle"; then
        test_pass
    else
        test_fail "Expected cycle detection: $output"
    fi
    cleanup_wbs_env
}

test_missing_reference() {
    test_case "Missing reference detection"
    setup_wbs_env

    local output
    output=$(run_dependency_validation '{
      "task": "test",
      "work_packages": [
        {"id": "WP-1", "name": "A", "scope": "a", "expected_outputs": [], "dependencies": ["WP-99"]}
      ]
    }' 2>&1) || true

    if echo "$output" | grep -q "FAILED" && echo "$output" | grep -q "unknown"; then
        test_pass
    else
        test_fail "Expected missing reference error: $output"
    fi
    cleanup_wbs_env
}

test_wave_assignment_written_to_file() {
    test_case "Wave assignments are written back to wbs.json"
    setup_wbs_env

    run_dependency_validation '{
      "task": "test",
      "work_packages": [
        {"id": "WP-1", "name": "A", "scope": "a", "expected_outputs": [], "dependencies": []},
        {"id": "WP-2", "name": "B", "scope": "b", "expected_outputs": [], "dependencies": ["WP-1"]}
      ]
    }' > /dev/null

    local wave1 wave2
    wave1=$(wbs_wave WP-1)
    wave2=$(wbs_wave WP-2)

    if [[ "$wave1" == "1" && "$wave2" == "2" ]]; then
        test_pass
    else
        test_fail "Expected wave1=1, wave2=2, got wave1=$wave1, wave2=$wave2"
    fi
    cleanup_wbs_env
}

test_skill_file_updated() {
    test_case "flow-parallel.md contains wave-based execution"

    if grep -q "wave" "$(resolve_claude_skill_path "flow-parallel")" && \
       grep -q "Wave" "$(resolve_claude_skill_path "flow-parallel")" && \
       grep -q "STEP 4.5" "$(resolve_claude_skill_path "flow-parallel")"; then
        test_pass
    else
        test_fail "flow-parallel.md missing wave/dependency content"
    fi
}

test_backward_compat() {
    test_case "Empty dependencies still produce wave 1 (backward compat)"
    setup_wbs_env

    local output
    output=$(run_dependency_validation '{
      "task": "test",
      "work_packages": [
        {"id": "WP-1", "name": "A", "scope": "a", "expected_outputs": [], "dependencies": []},
        {"id": "WP-2", "name": "B", "scope": "b", "expected_outputs": [], "dependencies": []}
      ]
    }')

    # Should all be wave 1 when no dependencies
    local wave1 wave2
    wave1=$(wbs_wave WP-1)
    wave2=$(wbs_wave WP-2)

    if [[ "$wave1" == "1" && "$wave2" == "1" ]]; then
        test_pass
    else
        test_fail "Expected both wave 1, got wave1=$wave1, wave2=$wave2"
    fi
    cleanup_wbs_env
}

# Run all tests
test_no_dependencies_all_wave_1
test_linear_dependencies
test_diamond_dependencies
test_cycle_detection
test_missing_reference
test_wave_assignment_written_to_file
test_skill_file_updated
test_backward_compat

test_summary
;;

tangle-adequacy-json-v1)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$ROOT/scripts/lib/dispatch.sh"
source "$ROOT/scripts/lib/workflows.sh"
log_file="$TEST_TMP_DIR/adequacy-json.log"
log() { printf '%s %s\n' "$1" "$2" >> "$log_file"; }
test_suite "tangle adequacy JSON v1 contract"

pass_json='{"schema_version":1,"verdict":"pass","reasons":["Decomposition is adequate."],"scope_review":[]}'
fail_json='{"schema_version":1,"verdict":"fail","reasons":["The artifact has no owner."],"scope_review":[{"action":"add_write","path":"app/build.gradle.kts","reason":"The build artifact needs an explicit owner."}]}'

test_case "valid adequacy PASS JSON is accepted"
tangle_adequacy_json_output_usable "$pass_json" && test_pass || test_fail "valid PASS JSON rejected"

test_case "valid adequacy FAIL JSON is accepted"
tangle_adequacy_json_output_usable "$fail_json" && test_pass || test_fail "valid FAIL JSON rejected"

test_case "JSON review renders into historical internal format"
rendered="$(tangle_materialize_adequacy_response "$fail_json")"
if [[ "$rendered" == *"VERDICT: FAIL"* && "$rendered" == *"REASONS:"* && "$rendered" == *"ADD_WRITE: app/build.gradle.kts"* ]] && ! tangle_decomposition_adequacy_verdict "$rendered"; then
  test_pass
else
  test_fail "JSON review did not render correctly: $rendered"
fi

test_case "fenced adequacy JSON is repaired deterministically"
fenced=$'```json\n'"$pass_json"$'\n```'
tangle_adequacy_json_output_usable "$fenced" && test_pass || test_fail "fenced JSON rejected"

test_case "single JSON object surrounded by prose is repaired"
wrapped=$'Review result follows.\n'"$pass_json"$'\nEnd.'
tangle_adequacy_json_output_usable "$wrapped" && test_pass || test_fail "wrapped JSON rejected"

test_case "multiple adequacy JSON objects fail closed"
tangle_adequacy_json_output_usable "$pass_json $fail_json" && test_fail "multiple objects accepted" || test_pass

test_case "PASS without scope_review is accepted as an empty review"
pass_without_scope='{"schema_version":1,"verdict":"pass","reasons":["Decomposition is adequate."]}'
rendered="$(tangle_materialize_adequacy_response "$pass_without_scope")"
if [[ "$rendered" == *"VERDICT: PASS"* && "$rendered" == *"SCOPE_REVIEW: NONE"* ]]; then
  test_pass
else
  test_fail "PASS without scope_review rejected: $rendered"
fi

test_case "FAIL without scope_review still fails closed"
bad='{"schema_version":1,"verdict":"fail","reasons":["The artifact has no owner."]}'
tangle_adequacy_json_output_usable "$bad" && test_fail "FAIL without scope_review accepted" || test_pass

test_case "PASS cannot contain scope actions"
bad='{"schema_version":1,"verdict":"pass","reasons":["Looks good."],"scope_review":[{"action":"add_write","path":"src/a.ts","reason":"Contradiction."}]}'
tangle_adequacy_json_output_usable "$bad" && test_fail "PASS with scope action accepted" || test_pass

test_case "scope action rejects glob paths"
bad='{"schema_version":1,"verdict":"fail","reasons":["Needs scope."],"scope_review":[{"action":"add_write","path":"src/**","reason":"Too broad."}]}'
tangle_adequacy_json_output_usable "$bad" && test_fail "glob scope accepted" || test_pass

test_case "scope action rejects dot-segment traversal"
bad='{"schema_version":1,"verdict":"fail","reasons":["Needs scope."],"scope_review":[{"action":"add_write","path":"src/../.env","reason":"Unsafe path."}]}'
tangle_adequacy_json_output_usable "$bad" && test_fail "dot-segment path accepted" || test_pass

test_case "scope action permits a normalized leading dot slash"
good='{"schema_version":1,"verdict":"fail","reasons":["Needs scope."],"scope_review":[{"action":"add_write","path":"./src/a.ts","reason":"Concrete path."}]}'
tangle_adequacy_json_output_usable "$good" && test_pass || test_fail "leading dot slash rejected"

test_case "scope action rejects protected git paths"
bad='{"schema_version":1,"verdict":"fail","reasons":["Needs scope."],"scope_review":[{"action":"add_write","path":".GIT/hooks/pre-commit","reason":"Protected path."}]}'
tangle_adequacy_json_output_usable "$bad" && test_fail "protected git path accepted" || test_pass

test_case "schema version rejects JSON booleans"
bad='{"schema_version":true,"verdict":"pass","reasons":["Looks good."],"scope_review":[]}'
tangle_adequacy_json_output_usable "$bad" && test_fail "boolean schema version accepted" || test_pass

test_case "unknown fields fail closed"
bad='{"schema_version":1,"verdict":"pass","reasons":["Ok."],"scope_review":[],"extra":true}'
tangle_adequacy_json_output_usable "$bad" && test_fail "unknown field accepted" || test_pass

test_case "legacy textual review remains accepted but deprecated"
legacy=$'VERDICT: PASS\nREASONS: adequate\nSCOPE_REVIEW: NONE'
: > "$log_file"
if tangle_decomposition_adequacy_response_valid "$legacy" && tangle_materialize_adequacy_response "$legacy" >/dev/null && grep -q 'Deprecated Tangle textual adequacy compatibility path used' "$log_file"; then
  test_pass
else
  test_fail "legacy compatibility path missing or unlogged"
fi

test_case "materialized JSON review is structurally valid without the deprecation warning"
: > "$log_file"
rendered="$(tangle_materialize_adequacy_response "$pass_json")"
if tangle_adequacy_legacy_response_valid "$rendered" && ! grep -q 'Deprecated Tangle textual adequacy' "$log_file"; then
  test_pass
else
  test_fail "materialized JSON review rejected or logged as deprecated"
fi

test_case "architect adequacy ratio raises only the tangle architect budget"
export OCTOPUS_CONTEXT_BUDGET=12000
export OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=1024
export OCTOPUS_CONTEXT_OVERHEAD_TOKENS=512
export OCTOPUS_OVERSIZE_STRATEGY=fail
probe=$(printf 'x%.0s' {1..24000})
unset OCTOPUS_TANGLE_ADEQUACY_CONTEXT_BUDGET_RATIO
base_status=0
enforce_context_budget "$probe" architect codex tangle >/dev/null 2>&1 || base_status=$?
export OCTOPUS_TANGLE_ADEQUACY_CONTEXT_BUDGET_RATIO=80
override_status=0
enforce_context_budget "$probe" architect codex tangle >/dev/null 2>&1 || override_status=$?
unset OCTOPUS_TANGLE_ADEQUACY_CONTEXT_BUDGET_RATIO OCTOPUS_CONTEXT_BUDGET OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS OCTOPUS_CONTEXT_OVERHEAD_TOKENS OCTOPUS_OVERSIZE_STRATEGY
if [[ "$base_status" -ne 0 && "$override_status" -eq 0 ]]; then
  test_pass
else
  test_fail "adequacy ratio did not widen only the scoped architect budget: base=$base_status override=$override_status"
fi

test_case "invalid adequacy ratio fails closed"
export OCTOPUS_CONTEXT_BUDGET=12000 OCTOPUS_TANGLE_ADEQUACY_CONTEXT_BUDGET_RATIO=101 OCTOPUS_OVERSIZE_STRATEGY=fail
status=0
enforce_context_budget "small" architect codex tangle >/dev/null 2>&1 || status=$?
unset OCTOPUS_CONTEXT_BUDGET OCTOPUS_TANGLE_ADEQUACY_CONTEXT_BUDGET_RATIO OCTOPUS_OVERSIZE_STRATEGY
[[ "$status" -ne 0 ]] && test_pass || test_fail "ratio above 100 was accepted"

test_case "adequacy fallback failure status is preserved"
saved_fallback_chain_function="$(declare -f run_agent_sync_fallback_chain)"
run_agent_sync_fallback_chain() { return 37; }
status=0
tangle_decomposition_adequacy_review "Original task" "Proposed decomposition" >/dev/null 2>&1 || status=$?
eval "$saved_fallback_chain_function"
[[ "$status" -eq 37 ]] && test_pass || test_fail "fallback failure status changed to $status"

test_summary
;;

tangle-decomposition-json-v1)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$ROOT/scripts/lib/workflows.sh"
log() { :; }
test_suite "tangle decomposition JSON v1 contract"

valid='{"schema_version":1,"subtasks":[{"id":1,"kind":"reasoning","title":"Audit","reads":["docs/plan.md"],"files":[],"creates":[],"task":"Audit the contract."},{"id":2,"kind":"coding","title":"Implement","reads":["docs/plan.md"],"files":["src/app.ts"],"creates":["src/test.ts"],"task":"Implement and test."}]}'

test_case "valid JSON v1 is accepted"
tangle_decomposition_json_output_usable "$valid" && test_pass || test_fail "valid JSON rejected"

test_case "JSON v1 renders to existing wire format"
wire="$(tangle_render_json_decomposition_output "$valid")"
if tangle_decomposition_wire_output_usable "$wire" && [[ "$wire" == *"2. [CODING] Implement"* && "$wire" == *"Files: src/app.ts"* && "$wire" == *"Creates: src/test.ts"* ]]; then test_pass; else test_fail "rendered wire output invalid"; fi

test_case "JSON v1 requires a coding subtask"
bad='{"schema_version":1,"subtasks":[{"id":1,"kind":"reasoning","title":"Audit","reads":["docs/plan.md"],"files":[],"creates":[],"task":"Audit the contract."}]}'
tangle_decomposition_json_output_usable "$bad" && test_fail "reasoning-only JSON accepted" || test_pass

test_case "JSON provider prose cannot add write scopes"
poisoned='{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Fix docs. Creates: extra/file.ts","reads":[],"files":["src/app.ts"],"creates":["src/test.ts"],"task":"Implement. Files: extra/file.ts"}]}'
poisoned_wire="$(tangle_render_json_decomposition_output "$poisoned")"
poisoned_scopes="$(tangle_extract_write_scopes "$poisoned_wire")"
if [[ "$poisoned_scopes" == $'src/app.ts\nsrc/test.ts' ]]; then test_pass; else test_fail "provider prose changed JSON scopes: $poisoned_wire"; fi

test_case "materializer prefers JSON v1"
if [[ "$(tangle_decomposition_source_format "$valid")" == json-v1 && "$(tangle_materialize_decomposition_output "$valid")" == "$wire" ]]; then test_pass; else test_fail "JSON v1 not primary"; fi

test_case "fenced JSON is repaired deterministically"
fenced=$'```json\n'"$valid"$'\n```'
[[ "$(tangle_decomposition_source_format "$fenced")" == json-v1 ]] && test_pass || test_fail "fenced JSON not repaired"

test_case "single JSON object surrounded by prose is repaired"
wrapped=$'Here is the requested object.\n'"$valid"$'\nEnd of response.'
tangle_decomposition_json_output_usable "$wrapped" && test_pass || test_fail "wrapped JSON not repaired"

test_case "multiple JSON objects fail closed"
tangle_decomposition_json_output_usable "$valid $valid" && test_fail "ambiguous JSON objects accepted" || test_pass

test_case "missing required field fails schema validation"
bad='{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Bad","reads":[],"files":["src/a.ts"],"creates":[]}]}'
tangle_decomposition_json_output_usable "$bad" && test_fail "missing task accepted" || test_pass

test_case "reasoning write scopes fail closed"
bad='{"schema_version":1,"subtasks":[{"id":1,"kind":"reasoning","title":"Bad","reads":[],"files":["src/a.ts"],"creates":[],"task":"Inspect."},{"id":2,"kind":"coding","title":"Good","reads":[],"files":["src/b.ts"],"creates":[],"task":"Edit."}]}'
tangle_decomposition_json_output_usable "$bad" && test_fail "reasoning write scope accepted" || test_pass

test_case "coding without write scope fails closed"
bad='{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Bad","reads":[],"files":[],"creates":[],"task":"Edit."}]}'
tangle_decomposition_json_output_usable "$bad" && test_fail "coding task without write scope accepted" || test_pass

test_case "ids must be contiguous from one"
bad='{"schema_version":1,"subtasks":[{"id":2,"kind":"coding","title":"Bad","reads":[],"files":["src/a.ts"],"creates":[],"task":"Edit."}]}'
tangle_decomposition_json_output_usable "$bad" && test_fail "noncontiguous id accepted" || test_pass

test_case "glob paths are rejected by JSON v1 before downstream scope validation"
bad='''{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Bad glob","reads":["src/**"],"files":["src/app.ts"],"creates":[],"task":"Edit."}]}'''
if tangle_decomposition_json_output_usable "$bad"; then test_fail "glob read scope accepted"; else test_pass; fi

test_case "unsafe JSON write scopes fail closed"
unsafe_scopes_rejected=true
for field in files creates; do
  for scope in "/tmp/out.ts" "../out.ts" "src/../out.ts" ".git/hooks/pre-commit" ".GIT/hooks/pre-commit"; do
    if [[ "$field" == files ]]; then
      bad=$(printf '{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Bad scope","reads":[],"files":["%s"],"creates":[],"task":"Edit."}]}' "$scope")
    else
      bad=$(printf '{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Bad scope","reads":[],"files":[],"creates":["%s"],"task":"Edit."}]}' "$scope")
    fi
    if tangle_decomposition_json_output_usable "$bad"; then
      test_fail "unsafe $field scope accepted: $scope"
      unsafe_scopes_rejected=false
      break 2
    fi
  done
done
if [[ "$unsafe_scopes_rejected" == true ]]; then test_pass; fi

test_case "root-level JSON write scopes remain valid"
valid_root='{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Update README","reads":[],"files":["README.md"],"creates":[],"task":"Update the root README."}]}'
if tangle_decomposition_json_output_usable "$valid_root"; then test_pass; else test_fail "root-level write scope rejected"; fi

test_case "an omitted empty scope array is read as []"
omitted="$(cat "$ROOT/tests/fixtures/tangle-decomposition-omitted-creates.json")"
omitted_wire="$(tangle_render_json_decomposition_output "$omitted" || true)"
if tangle_decomposition_json_output_usable "$omitted" && \
   [[ "$(tangle_decomposition_source_format "$omitted")" == json-v1 ]] && \
   [[ "$(tangle_parseable_subtask_count "$omitted_wire")" == 4 ]] && \
   [[ "$(printf '%s\n' "$omitted_wire" | sed -n 2p)" == "2. [CODING] "*" — Files: .docs/current/query/resolve-structure-cache.md, .docs/current/query/resolve-and-caching.md — Task: "* ]]; then
  test_pass
else
  test_fail "decomposition with an omitted creates array rejected: $omitted_wire"
fi

test_case "an omitted key with no default still fails closed"
bad="$(printf '%s\n' "$omitted" | jq -c 'del(.subtasks[1].task)')"
tangle_decomposition_json_output_usable "$bad" && test_fail "omitted task accepted" || test_pass

test_case "a coding subtask that omits both files and creates still fails closed"
bad="$(printf '%s\n' "$omitted" | jq -c 'del(.subtasks[1].files)')"
tangle_decomposition_json_output_usable "$bad" && test_fail "coding subtask without write scope accepted" || test_pass

test_case "a null or unknown scope key still fails closed"
null_scope="$(printf '%s\n' "$omitted" | jq -c '.subtasks[1].creates = null')"
unknown_key="$(printf '%s\n' "$omitted" | jq -c '.subtasks[1].writes = []')"
if tangle_decomposition_json_output_usable "$null_scope" || tangle_decomposition_json_output_usable "$unknown_key"; then
  test_fail "null creates or unknown key accepted"
else
  test_pass
fi

test_case "legacy wire is classified deprecated"
legacy='1. [CODING] Legacy — Files: src/a.ts — Task: edit it'
[[ "$(tangle_decomposition_source_format "$legacy")" == legacy-wire ]] && test_pass || test_fail "legacy wire classification wrong"

test_case "legacy markdown remains compatibility fallback"
legacy_md=$'### 1. [CODING] Legacy\n\n**Files:** `src/a.ts`\n\nImplement:\n- edit it'
[[ "$(tangle_decomposition_source_format "$legacy_md")" == legacy-markdown ]] && test_pass || test_fail "legacy markdown compatibility lost"

test_case "fallback validator accepts JSON without provider retry"
marker="$TEST_TMP_DIR/second-provider"
is_agent_available_v2() { return 0; }
octopus_explicit_provider_override() { return 0; }
octo_fallback_canonical_agent_spec() { printf "%s\n" "$1"; }
run_agent_sync_fallback_chain() { local validator="${6:-}"; if "$validator" "$valid"; then printf "%s\n" "$valid"; return 0; fi; : > "$marker"; return 1; }
out="$(tangle_run_decomposition_fallbacks primary fallback prompt 0)"
if [[ ! -e "$marker" ]] && tangle_decomposition_wire_output_usable "$out"; then test_pass; else test_fail "JSON contract did not stop fallback"; fi

test_case "a rejected decomposition names the rule and subtask on stderr"
reason_of() { { tangle_decomposition_output_usable "$1" >/dev/null; } 2>&1 || true; }
missing_task='{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Bad","reads":[],"files":["src/a.ts"],"creates":[]}]}'
unknown_key='{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Ok","reads":[],"files":["src/a.ts"],"creates":[],"task":"Edit."},{"id":2,"kind":"coding","title":"Bad","reads":[],"files":["src/b.ts"],"creates":[],"writes":[],"task":"Edit."}]}'
no_scope='{"schema_version":1,"subtasks":[{"id":1,"kind":"reasoning","title":"Audit","reads":[],"files":[],"creates":[],"task":"Audit."},{"id":2,"kind":"coding","title":"Bad","reads":[],"files":[],"creates":[],"task":"Edit."}]}'
unsafe='{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Bad","reads":[],"files":["../out.ts"],"creates":[],"task":"Edit."}]}'
r_missing="$(reason_of "$missing_task")"
r_unknown="$(reason_of "$unknown_key")"
r_scope="$(reason_of "$no_scope")"
r_unsafe="$(reason_of "$unsafe")"
r_prose="$(reason_of "I will look at the repository first.")"
r_valid="$({ tangle_decomposition_output_usable "$valid" >/dev/null; } 2>&1)"
if [[ "$r_missing" == "Tangle decomposition JSON v1 rejected: subtask 1 is missing task" && \
      "$r_unknown" == "Tangle decomposition JSON v1 rejected: subtask 2 has unknown keys" && \
      "$r_scope" == "Tangle decomposition JSON v1 rejected: subtask 2 is coding with no files or creates entry" && \
      "$r_unsafe" == "Tangle decomposition JSON v1 rejected: subtask 1 has a write scope that is not a safe relative path" && \
      "$r_prose" == "Tangle decomposition rejected: no single JSON v1 object"* && \
      -z "$r_valid" ]]; then
  test_pass
else
  test_fail "unexpected reasons: missing=[$r_missing] unknown=[$r_unknown] scope=[$r_scope] unsafe=[$r_unsafe] prose=[$r_prose] valid=[$r_valid]"
fi

test_summary
;;

tangle-decomposition-normalization)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$ROOT/scripts/lib/workflows.sh"
log() { :; }
test_suite "tangle deterministic decomposition normalization"
fixture="$ROOT/tests/fixtures/tangle-markdown-decomposition.md"
raw="$(cat "$fixture")"

test_case "wire parser rejects rich markdown directly"
if tangle_decomposition_wire_output_usable "$raw"; then test_fail "rich markdown unexpectedly matched wire format"; else test_pass; fi

test_case "semantic validator accepts deterministically normalizable markdown"
if tangle_decomposition_output_usable "$raw"; then test_pass; else test_fail "normalizable markdown was rejected"; fi

test_case "normalizer emits one parseable line per subtask"
normalized="$(tangle_materialize_decomposition_output "$raw")"
if [[ "$(tangle_parseable_subtask_count "$normalized")" == 3 && "$(tangle_parseable_coding_subtask_count "$normalized")" == 2 ]]; then test_pass; else test_fail "unexpected normalized counts"; fi

test_case "normalizer preserves read, write and create scopes"
if [[ "$normalized" == *"Reads: /context/approved-plan.md"* && "$normalized" == *"Files: app/build.gradle.kts, app/src/main/App.kt"* && "$normalized" == *"Creates: app/src/main/AuthScreen.kt"* ]]; then test_pass; else test_fail "scope clauses were not preserved"; fi

test_case "normalizer preserves bare root-level scopes"
root_scope=$'### 1. [CODING] Root-level maintenance\n\n**Files:**\n- Makefile\n- scripts\n\nTask: Update the root-level build and scripts.'
root_normalized="$(tangle_materialize_decomposition_output "$root_scope")"
if [[ "$root_normalized" == *"Files: Makefile, scripts"* ]]; then test_pass; else test_fail "bare root-level scopes were dropped: $root_normalized"; fi

test_case "scope headings without colons are accepted conservatively"
headingless=$'### 1. [CODING] Headingless\n\n**Files**\n- `src/a.ts`\n\n**Creates**\n- `src/b.ts`\n\n**Expected output**\n- Implement the change.\n\n**Verification**\n- Run tests.\n\n**Dependencies:** none.'
headingless_out="$(tangle_materialize_decomposition_output "$headingless")"
if [[ "$headingless_out" == *"Files: src/a.ts"* && "$headingless_out" == *"Creates: src/b.ts"* && "$headingless_out" == *"Task: Implement the change. Run tests."* ]]; then
  test_pass
else
  test_fail "headingless sections not normalized: $headingless_out"
fi

test_case "scope prose does not grant backticked secret or sentinel paths"
prose=$'### 1. [CODING] Conservative scopes\n\n**Reads**\n- Tracked files, excluding credentials, `.env`, and auth stores\n- `src/a.ts`\n\n**Files**\n- `src/a.ts`\n\n**Creates**\n- None\n\nTask: edit it'
prose_out="$(tangle_materialize_decomposition_output "$prose")"
if [[ "$prose_out" == *"Reads: src/a.ts"* && "$prose_out" != *".env"* && "$prose_out" != *"Creates: None"* ]]; then
  test_pass
else
  test_fail "prose leaked into scope authority: $prose_out"
fi

test_case "normalizer derives task prose without acceptance boilerplate"
if [[ "$normalized" == *"Task: Implement and verify:"* && "$normalized" == *"Replace anonymous startup"* && "$normalized" != *"Acceptance evidence"* ]]; then test_pass; else test_fail "task prose normalization is wrong"; fi

test_case "normalizer protects title and task separators"
separator_input=$'### 1. [CODING] Preserve parser - error details\n\nFiles: scripts\n\nTask: Keep em dash — and hyphen - text intact.'
separator_normalized="$(tangle_materialize_decomposition_output "$separator_input")"
separator_task="$(tangle_extract_structured_clause "$separator_normalized" Task || true)"
if [[ "$separator_normalized" == *"Preserve parser | error details"* && "$separator_task" == *"Keep em dash | and hyphen | text intact."* ]]; then test_pass; else test_fail "wire separators truncated normalized prose: $separator_normalized"; fi

test_case "provider title and task prose cannot manufacture scope clauses"
injected=$'### 1. [CODING] Explain Creates: extra.ts\n\n**Files:** `src/app.ts`\n\nTask: Document Files: evil.ts and Creates: extra.ts without granting them.'
injected_out="$(tangle_materialize_decomposition_output "$injected")"
write_scopes="$(tangle_extract_write_scopes "$injected_out")"
if [[ "$write_scopes" == "src/app.ts" && "$injected_out" == *"Creates= extra.ts"* && "$injected_out" == *"Files= evil.ts"* ]]; then
  test_pass
else
  test_fail "provider prose escaped into authority: output=$injected_out scopes=$write_scopes"
fi

test_case "provider clause labels cannot add markdown write scopes"
scope_poison_input=$'### 1. [CODING] Fix docs. Creates: extra/file.ts\n\nFiles: `src/a.ts`\n\nTask: Implement. Files: extra/file.ts'
scope_poison_normalized="$(tangle_materialize_decomposition_output "$scope_poison_input")"
scope_poison_scopes="$(tangle_extract_write_scopes "$scope_poison_normalized")"
if [[ "$scope_poison_scopes" == "src/a.ts" ]]; then test_pass; else test_fail "provider prose changed Markdown scopes: $scope_poison_normalized"; fi

test_case "coding markdown without write scope fails closed"
bad=$'### 1. [CODING] Missing scope\n\nImplement the feature.'
if tangle_decomposition_output_usable "$bad"; then test_fail "coding task without write authority was accepted"; else test_pass; fi

test_case "reasoning-only markdown remains unusable for implementation decomposition"
reason=$'### 1. [REASONING] Inspect\n\nTask: inspect only.'
if tangle_decomposition_output_usable "$reason"; then test_fail "reasoning-only decomposition was accepted"; else test_pass; fi

test_case "fallback chain stops at first provider when local normalization succeeds"
marker="$TEST_TMP_DIR/second-provider-called"
is_agent_available_v2() { return 0; }
octopus_explicit_provider_override() { return 0; }
octo_fallback_canonical_agent_spec() { printf '%s\n' "$1"; }
run_agent_sync_fallback_chain() {
  local validator="${6:-}"
  if "$validator" "$raw"; then
    printf '%s\n' "$raw"
    return 0
  fi
  : > "$marker"
  return 1
}
out="$(tangle_run_decomposition_fallbacks primary fallback prompt 0)"
if [[ ! -e "$marker" ]] && tangle_decomposition_wire_output_usable "$out"; then test_pass; else test_fail "local repair did not prevent provider fallback"; fi

test_case "fallback chain returns its failure status"
run_agent_sync_fallback_chain() {
  return 37
}
if tangle_run_decomposition_fallbacks primary fallback prompt 0; then
  test_fail "fallback helper masked fallback-chain failure"
else
  fallback_rc=$?
  if [[ "$fallback_rc" == 37 ]]; then test_pass; else test_fail "unexpected fallback status: $fallback_rc"; fi
fi

test_case "legacy fallback materializes output and retries after normalization failure"
unset -f is_agent_available_v2 2>/dev/null || true
run_agent_sync() {
  if [[ "$1" == "primary" ]]; then
    printf '%s\n' 'provider returned prose without subtasks'
  else
    printf '%s\n' "$raw"
  fi
}
legacy_out="$(tangle_run_decomposition_fallbacks primary fallback prompt 0)"
if tangle_decomposition_wire_output_usable "$legacy_out"; then test_pass; else test_fail "legacy fallback did not materialize and retry: output=$legacy_out"; fi

test_case "direct legacy compatibility path logs deprecation"
direct_log="$TEST_TMP_DIR/direct-compatibility-log"
: > "$direct_log"
log() { printf '%s\n' "$*" >> "$direct_log"; }
run_agent_sync() { printf '%s\n' '1. [CODING] Legacy — Files: src/a.ts — Task: edit it'; }
direct_out="$(tangle_run_decomposition_fallbacks primary fallback prompt 0)"
if [[ "$direct_out" == *"Files: src/a.ts"* ]] && grep -Fq "WARN Deprecated Tangle wire decomposition compatibility path used" "$direct_log"; then
  test_pass
else
  test_fail "direct legacy path did not log deprecation: output=$direct_out log=$(cat "$direct_log")"
fi

test_case "redecomposition materializes accepted structured Markdown before returning"
is_agent_available_v2() { return 0; }
run_agent_sync_fallback_chain() {
  printf '%s\n' "$raw"
  return 0
}
redecomposed_out="$(tangle_redecompose original-task previous-output validation-reason)"
if tangle_decomposition_wire_output_usable "$redecomposed_out" && \
   [[ "$redecomposed_out" == *"Files: app/build.gradle.kts, app/src/main/App.kt"* ]]; then
  test_pass
else
  test_fail "redecomposition returned unmaterialized output: $redecomposed_out"
fi

test_case "redecomposition returns fallback-chain failure status"
run_agent_sync_fallback_chain() {
  return 37
}
if tangle_redecompose original-task previous-output validation-reason; then
  test_fail "redecomposition masked fallback-chain failure"
else
  redecompose_rc=$?
  if [[ "$redecompose_rc" == 37 ]]; then test_pass; else test_fail "unexpected redecomposition status: $redecompose_rc"; fi
fi

test_case "already-valid wire format remains unchanged"
wire='1. [CODING] Edit — Files: src/app.ts — Task: implement it'
if [[ "$(tangle_materialize_decomposition_output "$wire")" == "$wire" ]]; then test_pass; else test_fail "wire format was rewritten"; fi

test_summary
;;

tangle-explicit-new-scopes)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT_REPO="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT_REPO/scripts/lib/workflows.sh"

test_suite "tangle explicit new scope preservation"

fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
mkdir -p "$fixture/apps/server/src" "$fixture/apps/web/src"
printf 'root\n' > "$fixture/README.md"
printf '{}\n' > "$fixture/package.json"
printf 'server\n' > "$fixture/apps/server/src/index.js"
printf 'web\n' > "$fixture/apps/web/src/main.jsx"
git -C "$fixture" init -q
git -C "$fixture" config user.email test@example.com
git -C "$fixture" config user.name Test
git -C "$fixture" add .
git -C "$fixture" commit -qm init
export PROJECT_ROOT="$fixture"

test_case "preserves existing tracked file"
if tangle_scope_is_known_or_explicit_new_file "README.md"; then test_pass; else test_fail "tracked file rejected"; fi

test_case "preserves invented development directory under existing ancestor"
if tangle_scope_is_known_or_explicit_new_file "apps/server/src/development-scope/"; then test_pass; else test_fail "new anchored directory rejected"; fi

test_case "preserves invented new file under existing ancestor"
if tangle_scope_is_known_or_explicit_new_file "apps/server/src/development-scope/handler.js"; then test_pass; else test_fail "new anchored file rejected"; fi

test_case "rejects unanchored top-level invented tree"
if tangle_scope_is_known_or_explicit_new_file "totally-invented-tree/deep/file.js"; then test_fail "unanchored tree accepted"; else test_pass; fi

test_case "rejects traversal"
if tangle_scope_is_known_or_explicit_new_file "apps/server/../../outside.js"; then test_fail "traversal accepted"; else test_pass; fi

test_case "rejects absolute path"
if tangle_scope_is_known_or_explicit_new_file "/tmp/outside.js"; then test_fail "absolute path accepted"; else test_pass; fi

test_case "rejects glob scope"
if tangle_scope_is_known_or_explicit_new_file "apps/server/src/**"; then test_fail "glob accepted"; else test_pass; fi

# macOS APFS/HFS+ is case-insensitive by default and is this project's primary
# platform, so a literal `.git` match let these through — and `.GIT/hooks/*`
# resolves to the real hook directory, making it arbitrary code execution on the
# next commit. A guard whose suite never tries a case variant passes while the
# hole is open, which is what happened here.
test_case "rejects .git"
if tangle_scope_is_known_or_explicit_new_file ".git/config"; then test_fail ".git accepted"; else test_pass; fi

for variant in ".GIT/config" ".Git/hooks/pre-commit" ".gIt/HOOKS/pre-commit"; do
    test_case "rejects case variant $variant"
    if tangle_scope_is_known_or_explicit_new_file "$variant"; then
        test_fail "$variant accepted — resolves into .git on a case-insensitive filesystem"
    else
        test_pass
    fi
done

test_case "rejects a whitespace-only scope"
if tangle_scope_is_known_or_explicit_new_file "  "; then test_fail "whitespace-only scope accepted"; else test_pass; fi

test_case "explicit new scope does not fall back to README heuristic"
subtasks='1. [CODING] Docs — Files: README.md — Task: Update documentation and acceptance notes.
2. [CODING] Development scope — Files: apps/server/src/development-scope/ — Task: Implement a new development-only server module and tests.'
if tangle_validate_parallel_write_scopes "$subtasks"; then
    test_pass
else
    test_fail "valid new scope falsely overlapped README.md"
fi

test_case "new parent and child scopes still overlap"
subtasks='1. [CODING] Parent — Files: apps/server/src/development-scope/ — Task: Implement parent module.
2. [CODING] Child — Files: apps/server/src/development-scope/child.js — Task: Implement child module.'
if reason=$(tangle_validate_parallel_write_scopes "$subtasks"); then
    test_fail "parent/child overlap was accepted"
elif [[ "$reason" == *"overlaps"* ]]; then
    test_pass
else
    test_fail "unexpected overlap reason: $reason"
fi

test_summary
;;

tangle-file-coverage)
# Regression checks for /octo:develop explicit file coverage validation.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TESTING="$PROJECT_ROOT/scripts/lib/testing.sh"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "tangle explicit file coverage"

test_case "testing.sh has valid bash syntax"
if bash -n "$TESTING" 2>/dev/null; then
    test_pass
else
    test_fail "syntax error in testing.sh"
fi

# shellcheck source=/dev/null
source "$TESTING"

RED=""
GREEN=""
YELLOW=""
NC=""
_BOX_TOP=""
_BOX_BOT=""
DIM=""
MAX_QUALITY_RETRIES=0
QUALITY_THRESHOLD=75
LOOP_UNTIL_APPROVED=false
CI_MODE=true
OCTOPUS_ANTISYCOPHANCY=false
OCTOPUS_FILE_VALIDATION=false
FAILED_SUBTASKS=""

log() { :; }
record_task_metric() { :; }
write_structured_decision() { :; }
retry_failed_subtasks() { :; }
evaluate_quality_branch() { echo "proceed"; }
get_gate_threshold() { echo "75"; }

TEST_TMP_DIR="${TEST_TMP_DIR:-/tmp/octopus-tests-$$}"
RESULTS_DIR="$TEST_TMP_DIR/tangle-file-coverage"
rm -rf "$RESULTS_DIR"
mkdir -p "$RESULTS_DIR"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM

write_success_result() {
    local file="$1"
    local output="$2"
    cat > "$file" <<EOF
# Agent: codex
# Task ID: tangle-coverage-0
# Role: implementer
# Phase: tangle
# Prompt: Generic implementation slice

## Output
${output}

## Status: SUCCESS
EOF
}

original_prompt="Update src/lib/templates/NA10_HANDLE_SILENCE.ts and src/lib/templates/NA20_REQUEST_MISSING_INFO.ts."

write_success_result "$RESULTS_DIR/codex-tangle-coverage-0.md" \
    "Updated src/lib/templates/NA10_HANDLE_SILENCE.ts and validated tests."

test_case "missing explicit file coverage fails validation"
if validate_tangle_results "coverage" "$original_prompt" >/dev/null 2>&1; then
    test_fail "validation passed even though NA20 was never covered by any tangle output"
else
    report="$(cat "$RESULTS_DIR/tangle-validation-coverage.md")"
    if [[ "$report" == *"Quality Gate: FAILED"* ]] && \
       [[ "$report" == *"Missing Explicit File Coverage"* ]] && \
       [[ "$report" == *"src/lib/templates/NA20_REQUEST_MISSING_INFO.ts"* ]]; then
        test_pass
    else
        test_fail "validation failed without reporting the missing explicit file coverage"
    fi
fi

rm -f "$RESULTS_DIR"/*.md
write_success_result "$RESULTS_DIR/codex-tangle-coverage-0.md" \
    "Updated src/lib/templates/NA10_HANDLE_SILENCE.ts and validated tests."

retry_called=0
retry_failed_subtasks() {
    retry_called=1
    captured_failed_subtasks="$FAILED_SUBTASKS"
    write_success_result "$RESULTS_DIR/codex-tangle-coverage-0.md" \
        "Updated src/lib/templates/NA10_HANDLE_SILENCE.ts and src/lib/templates/NA20_REQUEST_MISSING_INFO.ts."
}
MAX_QUALITY_RETRIES=1

test_case "hard-gate coverage failure retries even when success rate is 100 percent"
if validate_tangle_results "coverage" "$original_prompt" >/dev/null 2>&1; then
    if [[ "$retry_called" -eq 1 ]] && \
       [[ "$captured_failed_subtasks" == *"result:$RESULTS_DIR/codex-tangle-coverage-0.md"* ]]; then
        test_pass
    else
        test_fail "hard gate failure passed without queueing the successful implementer result for retry"
    fi
else
    test_fail "hard gate retry did not recover after retry supplied missing explicit file coverage"
fi

test_case "retry supervision failure aborts validation before another pass"
rm -f "$RESULTS_DIR"/*.md
write_success_result "$RESULTS_DIR/codex-tangle-coverage-0.md" \
    "Updated src/lib/templates/NA10_HANDLE_SILENCE.ts."
retry_called=0
validation_sleeps=0
sleep() { validation_sleeps=$((validation_sleeps + 1)); }
retry_failed_subtasks() {
    retry_called=$((retry_called + 1))
    # A late output must not rescue a failed ownership/cancellation check.
    write_success_result "$RESULTS_DIR/codex-tangle-coverage-0.md" \
        "Updated src/lib/templates/NA10_HANDLE_SILENCE.ts and src/lib/templates/NA20_REQUEST_MISSING_INFO.ts."
    return 71
}
retry_rc=0
validate_tangle_results "coverage" "$original_prompt" >/dev/null 2>&1 || retry_rc=$?
if [[ "$retry_rc" -eq 75 && "$retry_called" -eq 1 && "$validation_sleeps" -eq 0 ]]; then
    test_pass
else
    test_fail "validation continued after retry supervision failed"
fi
unset -f sleep
MAX_QUALITY_RETRIES=0
retry_failed_subtasks() { :; }

rm -f "$RESULTS_DIR"/*.md
write_success_result "$RESULTS_DIR/codex-tangle-coverage-0.md" \
    "Updated src/lib/templates/NA10_HANDLE_SILENCE.ts and validated tests."

test_case "hard-gate coverage failure aborts when retry budget is exhausted"
if validate_tangle_results "coverage" "$original_prompt" >/dev/null 2>&1; then
    test_fail "validation passed despite missing coverage and no retry budget"
else
    report="$(cat "$RESULTS_DIR/tangle-validation-coverage.md")"
    if [[ "$report" == *"Decision Branch: abort"* ]] && \
       [[ "$report" == *"Retry Attempts: 0/0"* ]]; then
        test_pass
    else
        test_fail "hard gate failure did not abort clearly after retry budget was exhausted"
    fi
fi

rm -f "$RESULTS_DIR"/*.md
write_success_result "$RESULTS_DIR/codex-tangle-coverage-0.md" \
    "Updated src/lib/templates/NA10_HANDLE_SILENCE.ts and src/lib/templates/NA20_REQUEST_MISSING_INFO.ts."

test_case "covered explicit files keep validation passing"
if validate_tangle_results "coverage" "$original_prompt" >/dev/null 2>&1; then
    test_pass
else
    test_fail "validation failed even though all explicit files were covered"
fi

test_case "explicit file coverage requires exact file tokens"
missing=$(check_explicit_file_coverage \
    "Update src/foo.ts." \
    "Updated src/foo.tsx and src/foo.ts.bak.")
if [[ "$missing" == *"src/foo.ts"* ]]; then
    test_pass
else
    test_fail "partial filename matches were treated as exact coverage"
fi

test_case "read context is not a required output"
if missing=$(check_explicit_file_coverage 'Read ./SPEC.md. Implement src/main.ts.' 'Implemented src/main.ts.') && [[ -z "$missing" ]]; then test_pass; else test_fail "read context became an output obligation"; fi

test_case "standalone add instructions still require their declared output"
if missing=$(check_explicit_file_coverage 'Add src/new.ts' 'done') && [[ "$missing" == src/new.ts ]]; then test_pass; else test_fail "add instruction lost its output obligation"; fi

test_case "standalone write targets on the next line remain required"
if missing=$(check_explicit_file_coverage $'Read\n./SPEC.md\nUpdate\nsrc/main.ts' 'done') && [[ "$missing" == src/main.ts ]]; then test_pass; else test_fail "multiline instruction lost its target or required the read input"; fi

test_case "read context after a write instruction stays outside output coverage"
if missing=$(check_explicit_file_coverage 'Update src/main.ts. Read ./SPEC.md.' 'Implemented src/main.ts.') && [[ -z "$missing" ]]; then test_pass; else test_fail "following read context became a required output"; fi

for instruction in \
    'Implement read support in src/parser.ts' \
    'Update context handling in src/parser.ts' \
    'Fix input parsing in src/parser.ts' \
    'Add review output to src/parser.ts'; do
    test_case "write instruction retains its target: $instruction"
    if missing=$(check_explicit_file_coverage "$instruction" 'done') && [[ "$missing" == src/parser.ts ]]; then
        test_pass
    else
        test_fail "write instruction lost its target: $instruction"
    fi
done

test_case "bulleted read context stays separate from a write containing a context word"
if missing=$(check_explicit_file_coverage $'- Read ./SPEC.md\n- Implement read support in src/parser.ts' 'done') && [[ "$missing" == src/parser.ts ]]; then test_pass; else test_fail "bullet boundaries lost the target or required context"; fi

test_case "numbered and polite instructions preserve the read boundary"
if missing=$(check_explicit_file_coverage $'1. Please update context handling in src/parser.ts\n2. Read ./SPEC.md' 'done') && [[ "$missing" == src/parser.ts ]]; then test_pass; else test_fail "numbered instruction boundaries changed coverage"; fi

for instruction in 'Update src/parser.ts; read ./SPEC.md' 'Update src/parser.ts;read ./SPEC.md'; do
    test_case "semicolon separates read context from a write target: $instruction"
    if missing=$(check_explicit_file_coverage "$instruction" 'done') && [[ "$missing" == src/parser.ts ]]; then test_pass; else test_fail "semicolon boundary changed coverage"; fi
done

for instruction in \
    'Read ./SPEC.md, then update src/main.ts.' \
    'Read ./SPEC.md and then implement read support in src/main.ts.'; do
    test_case "coordinated instruction requires its output: $instruction"
    if missing=$(check_explicit_file_coverage "$instruction" 'done') && [[ "$missing" == src/main.ts ]]; then
        test_pass
    else
        test_fail "coordinated instruction lost its target: $instruction"
    fi
done

for action in Rename Move; do
    test_case "$action requires source and destination references"
    if missing=$(check_explicit_file_coverage "$action src/old.ts to src/new.ts" 'done') &&
       [[ "$missing" == $'src/new.ts\nsrc/old.ts' ]]; then
        test_pass
    else
        test_fail "$action lost its output obligations"
    fi
done

test_case "standalone parser failure cannot pass as empty coverage"
if (python3() { return 73; }; check_explicit_file_coverage 'Update src/main.ts' 'done') >/dev/null 2>&1; then
    test_fail "unavailable instruction parser passed coverage"
else
    test_pass
fi

for instruction in \
    'Read ./SPEC.md and update src/main.ts.' \
    'Read ./SPEC.md, update src/main.ts' \
    'You should update src/main.ts.' \
    'After reading ./SPEC.md, implement src/main.ts' \
    'Implement parser and read support in src/main.ts'; do
    test_case "ordinary write wording retains its output: $instruction"
    if missing=$(check_explicit_file_coverage "$instruction" 'done') && [[ "$missing" == src/main.ts ]]; then
        test_pass
    else
        test_fail "unexpected required outputs: [$missing]"
    fi
done

test_case "unavailable coverage replaces an earlier successful report"
if (
    check_explicit_file_coverage() { return 73; }
    printf '### Quality Gate: PASSED\n' > "$RESULTS_DIR/tangle-validation-coverage.md"
    if validate_tangle_results coverage 'Update src/main.ts' >/dev/null 2>&1; then exit 1; fi
    grep -q 'Quality Gate: FAILED' "$RESULTS_DIR/tangle-validation-coverage.md" &&
        grep -q 'Unable to verify declared output coverage' "$RESULTS_DIR/tangle-validation-coverage.md" &&
        ! grep -q 'Quality Gate: PASSED' "$RESULTS_DIR/tangle-validation-coverage.md"
); then test_pass; else test_fail "coverage failure left an absent or stale report"; fi

for inherited in absent populated; do
    test_case "empty managed scopes use textual coverage with $inherited inherited scopes"
    if (
        source "$PROJECT_ROOT/scripts/lib/workflows.sh"
        tangle_authorized_write_scopes() { :; }
        tangle_authorized_read_scopes() { :; }
        tangle_changed_paths_outside_write_scopes() { :; }
        tangle_append_write_scope_contract_report() { :; }
        validate_tangle_results() {
            local missing
            missing=$(check_explicit_file_coverage "$2" 'done') || return 1
            [[ "$missing" == src/main.ts && "${TANGLE_REQUIRED_OUTPUT_SCOPES+x}" != x ]]
        }
        unset TANGLE_REQUIRED_OUTPUT_SCOPES
        if [[ "$inherited" == populated ]]; then TANGLE_REQUIRED_OUTPUT_SCOPES=ignored; fi
        tangle_validate_results_with_scope_contract coverage 'Update src/main.ts' '' '1. [CODING] Update the implementation' || exit 1
        if [[ "$inherited" == populated ]]; then [[ "$TANGLE_REQUIRED_OUTPUT_SCOPES" == ignored ]]; fi
    ); then test_pass; else test_fail "empty scopes bypassed coverage or changed caller state"; fi
done

test_case "comma-separated read inputs stay outside the output obligations"
if missing=$(check_explicit_file_coverage 'Read ./SPEC.md, ./DESIGN.md, then update src/main.ts.' 'Updated src/main.ts') && [[ -z "$missing" ]]; then
    test_pass
else
    test_fail "read-only list became required output: [$missing]"
fi

test_case "sequenced read context does not become an output obligation"
if missing=$(check_explicit_file_coverage 'First read ./SPEC.md, then update src/main.ts' 'Updated src/main.ts') && [[ -z "$missing" ]]; then test_pass; else test_fail "sequenced read context became required: [$missing]"; fi

for instruction in 'Read ./SPEC.md to update src/main.ts' 'Read ./SPEC.md;update src/main.ts'; do
    test_case "read-purpose or adjacent sequencing retains the write target: $instruction"
    if missing=$(check_explicit_file_coverage "$instruction" 'done') && [[ "$missing" == src/main.ts ]]; then test_pass; else test_fail "write target was omitted: [$missing]"; fi
done

test_case "managed coverage uses files rather than textual echoes"
mkdir -p "$TEST_TMP_DIR/repo/src"
printf 'implementation\n' > "$TEST_TMP_DIR/repo/src/main.ts"
printf 'documentation\n' > "$TEST_TMP_DIR/repo/README.md"
PROJECT_ROOT="$TEST_TMP_DIR/repo"
TANGLE_REQUIRED_OUTPUT_SCOPES=$'src/main.ts\n./README.md'
if missing=$(check_explicit_file_coverage 'Read ../outside/guide.md' 'done') && [[ -z "$missing" ]]; then test_pass; else test_fail "existing outputs needed textual echoes or external context"; fi

test_case "a missing declared output still fails despite a model claiming it exists"
TANGLE_REQUIRED_OUTPUT_SCOPES=$'src/main.ts\ntests/missing.test.ts'
if [[ "$(check_explicit_file_coverage '' 'Created tests/missing.test.ts')" == 'tests/missing.test.ts' ]]; then test_pass; else test_fail "missing required artifact passed"; fi

test_case "symlinks cannot satisfy output coverage"
ln -s "$TEST_TMP_DIR/repo/src/main.ts" "$TEST_TMP_DIR/repo/link.ts"
TANGLE_REQUIRED_OUTPUT_SCOPES=link.ts
if [[ "$(check_explicit_file_coverage '' '')" == 'link.ts' ]]; then test_pass; else test_fail "symbolic output was accepted"; fi
test_case "empty output directories remain incomplete"
mkdir -p "$TEST_TMP_DIR/repo/empty"
TANGLE_REQUIRED_OUTPUT_SCOPES=empty
if [[ "$(check_explicit_file_coverage '' '')" == 'empty' ]]; then test_pass; else test_fail "empty output directory passed"; fi

test_case "tracked deletions can satisfy a declared edit scope"
git -C "$PROJECT_ROOT" init -q
git -C "$PROJECT_ROOT" -c user.name=Test -c user.email=test@example.com add README.md
git -C "$PROJECT_ROOT" -c user.name=Test -c user.email=test@example.com commit -qm baseline
TANGLE_REQUIRED_OUTPUT_BASELINE=$(git -C "$PROJECT_ROOT" rev-parse HEAD)
rm "$PROJECT_ROOT/README.md"
TANGLE_REQUIRED_OUTPUT_SCOPES=README.md
if missing=$(check_explicit_file_coverage '' '') && [[ -z "$missing" ]]; then test_pass; else test_fail "intentional tracked deletion was rejected"; fi
unset TANGLE_REQUIRED_OUTPUT_SCOPES TANGLE_REQUIRED_OUTPUT_BASELINE PROJECT_ROOT

test_case "managed scopes resolve from the Git root when launched in a package"
PROJECT_ROOT="$TEST_TMP_DIR/deletion-repo"
mkdir -p "$PROJECT_ROOT/pkg" "$PROJECT_ROOT/src/obsolete"
git -C "$PROJECT_ROOT" init -q
printf 'old\n' > "$PROJECT_ROOT/src/old.ts"
printf 'obsolete\n' > "$PROJECT_ROOT/src/obsolete/index.ts"
git -C "$PROJECT_ROOT" add src
git -C "$PROJECT_ROOT" -c user.name=Test -c user.email=test@example.com commit -qm baseline
TANGLE_REQUIRED_OUTPUT_BASELINE=$(git -C "$PROJECT_ROOT" rev-parse HEAD)
printf 'new\n' > "$PROJECT_ROOT/pkg/a.txt"
PROJECT_ROOT="$PROJECT_ROOT/pkg"
TANGLE_REQUIRED_OUTPUT_SCOPES=pkg/a.txt
if missing=$(check_explicit_file_coverage '' '') && [[ -z "$missing" ]]; then test_pass; else test_fail "package root was duplicated in the output path"; fi
PROJECT_ROOT="${PROJECT_ROOT%/pkg}"

test_case "staged renames satisfy both removed and created scopes"
git -C "$PROJECT_ROOT" mv src/old.ts src/new.ts
TANGLE_REQUIRED_OUTPUT_SCOPES=$'src/old.ts\nsrc/new.ts'
if missing=$(check_explicit_file_coverage '' '') && [[ -z "$missing" ]]; then test_pass; else test_fail "rename source was not recognized as removed"; fi

test_case "an intentionally emptied tracked directory satisfies its removal scope"
rm "$PROJECT_ROOT/src/obsolete/index.ts"
TANGLE_REQUIRED_OUTPUT_SCOPES=src/obsolete/
if missing=$(check_explicit_file_coverage '' '') && [[ -z "$missing" ]]; then test_pass; else test_fail "tracked directory removal was rejected"; fi

test_case "a fully removed tracked directory satisfies its removal scope"
rmdir "$PROJECT_ROOT/src/obsolete"
if missing=$(check_explicit_file_coverage '' '') && [[ -z "$missing" ]]; then test_pass; else test_fail "absent removed directory was rejected"; fi

test_case "an uncreated directory has no baseline deletion evidence"
TANGLE_REQUIRED_OUTPUT_SCOPES=src/missing/
if [[ "$(check_explicit_file_coverage '' '')" == src/missing/ ]]; then test_pass; else test_fail "a new missing output passed as a deletion"; fi

test_case "coverage retains previously configured trust for a shared checkout"
real_git=$(command -v git)
if GIT_TEST_ASSUME_DIFFERENT_OWNER=1 "$real_git" -C "$PROJECT_ROOT" rev-parse --show-toplevel >/dev/null 2>&1; then
    test_skip "Git ownership protection is unavailable or this checkout is already trusted"
else
    # Git's native ownership test switch avoids privileged chown in this fixture.
    mkdir -p "$TEST_TMP_DIR/shared-bin" "$TEST_TMP_DIR/shared-profile/git"
    printf '[safe]\n\tdirectory = %s\n' "$PROJECT_ROOT" > "$TEST_TMP_DIR/shared-profile/git/config"
    cat > "$TEST_TMP_DIR/shared-bin/git" <<'SH'
#!/usr/bin/env bash
GIT_TEST_ASSUME_DIFFERENT_OWNER=1 exec "$COVERAGE_REAL_GIT" "$@"
SH
    chmod 755 "$TEST_TMP_DIR/shared-bin/git"
    TANGLE_REQUIRED_OUTPUT_SCOPES=src/new.ts
    if missing=$(XDG_CONFIG_HOME="$TEST_TMP_DIR/shared-profile" PATH="$TEST_TMP_DIR/shared-bin:$PATH" COVERAGE_REAL_GIT="$real_git" check_explicit_file_coverage '' '') && [[ -z "$missing" ]]; then test_pass; else test_fail "isolated coverage discarded authorized checkout trust"; fi
fi

test_case "an unreadable baseline fails the coverage check rather than returning empty success"
TANGLE_REQUIRED_OUTPUT_BASELINE=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
if missing=$(check_explicit_file_coverage '' '' 2>/dev/null); then test_fail "unreadable baseline was accepted"; else test_pass; fi
unset TANGLE_REQUIRED_OUTPUT_SCOPES TANGLE_REQUIRED_OUTPUT_BASELINE PROJECT_ROOT

test_summary
;;

tangle-memory-keeper-decomposition)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "tangle Memory Keeper decomposition regression"
export OCTOPUS_TANGLE_CODE_REVIEW=false
source "$PROJECT_ROOT/scripts/lib/testing.sh"
# shellcheck source=/dev/null
source "$WORKFLOWS"
CYAN=""; GREEN=""; MAGENTA=""; NC=""; TMUX_MODE=false; DRY_RUN=false; SUPPORTS_PARALLEL_FILE_SAFETY=false
TEST_TMP_DIR="${TEST_TMP_DIR:-/tmp/octopus-tests-$$}"
RESULTS_DIR="$TEST_TMP_DIR/memory-keeper"
LOGS_DIR="$RESULTS_DIR/logs"
WORKSPACE_DIR="$RESULTS_DIR/workspace"
rm -rf "$RESULTS_DIR"
mkdir -p "$WORKSPACE_DIR/.octo/agents" "$WORKSPACE_DIR/apps/web/src" "$WORKSPACE_DIR/apps/server/src" "$WORKSPACE_DIR/apps/server/data" "$WORKSPACE_DIR/docs"
touch "$WORKSPACE_DIR/package.json" "$WORKSPACE_DIR/.env.example" "$WORKSPACE_DIR/.gitignore" "$WORKSPACE_DIR/README.md" \
      "$WORKSPACE_DIR/apps/web/package.json" "$WORKSPACE_DIR/apps/web/src/main.jsx" "$WORKSPACE_DIR/apps/web/src/styles.css" "$WORKSPACE_DIR/apps/web/index.html" \
      "$WORKSPACE_DIR/apps/server/package.json" "$WORKSPACE_DIR/apps/server/src/index.js" "$WORKSPACE_DIR/docs/PRODUCT.md"
git -C "$WORKSPACE_DIR" init -q
git -C "$WORKSPACE_DIR" config user.email test@example.invalid
git -C "$WORKSPACE_DIR" config user.name test
git -C "$WORKSPACE_DIR" add .
git -C "$WORKSPACE_DIR" commit -qm baseline
trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM
PROJECT_ROOT="$WORKSPACE_DIR"
VALIDATION_CALLED=false
log(){ :; }
octopus_phase_banner(){ :; }
display_workflow_cost_estimate(){ return 0; }
reset_provider_lockouts(){ :; }
design_review_ceremony(){ :; }
fleet_dispatch_begin(){ :; }
fleet_dispatch_end(){ :; }
run_agent_sync(){
if [[ "${OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED:-}" == "tangle-decomposition-adequacy" ]]; then
  printf '%s\n' 'VERDICT: PASS' 'REASONS: fixture decomposition is adequate after consolidation' 'SCOPE_REVIEW: NONE'
  return 0
fi
cat <<'EOF'
1. [CODING] Baseline contracts and test scaffolding — Files: package.json, .env.example, .gitignore, README.md, apps/web/package.json, apps/server/package.json, docs/PRODUCT.md — Task: Audit existing scaffold, lock npm workspace layout (apps/web + apps/server), add repository scripts (test, build, check, lint), define documented API contract section, deterministic synthetic fixtures, and confirm runtime files are gitignored under apps/server/data.
2. [CODING] Server foundation, invitation, consent, prompts, recording, and memory-card — Files: apps/server/src/index.js, apps/server/data/ — Task: Implement HTTP server with health/readiness, JSON error envelope, MIME allowlist, upload limits, MediaStorage interface with local filesystem implementation, file-backed persistence for FamilySpace/Invitation/ConsentRecord/StoryPrompt/Recording/MemoryCard, invitation lifecycle, versioned consent, one-prompt-at-a-time gating, deterministic next-topic suggestion, multipart upload with validation, playback retrieval, deterministic memory-card generation behind interface, idempotent deletion with safe-repeat semantics, and invalid-transition guard tests.
3. [CODING] Web application flow — Files: apps/web/src/main.jsx, apps/web/src/styles.css, apps/web/index.html, apps/web/package.json — Task: Build mobile-first accessible inviter→storyteller→review flow with API client, state machine, MediaRecorder with pause/resume/discard/save, upload progress/retry, unsupported-browser fallback, playback, deletion confirmation, reduced-motion behavior, and keyboard-visible focus.
4. [REASONING] Quality validation and handoff evidence — Task: Run unit, integration, and browser tests (happy path + deletion + unsupported-recording + failed-upload recovery), execute npm test / npm run check / production web build, verify zero external services or secrets, confirm git status is clean outside runtime path, and produce final acceptance checklist with architecture summary, changed components, artifact paths, and documented limitations.
EOF
}
spawn_agent_capture_pid(){
  local task_id="$3"
  printf '%s\n' "$2" > "$RESULTS_DIR/${task_id}.prompt"
  printf '0\n' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
  printf '%s\n' "$$"
}
validate_tangle_results(){ VALIDATION_CALLED=true; }

tangle_develop "Run the approved Memory Keeper development plan." > "$RESULTS_DIR/run.out" 2>&1

test_case "Memory Keeper residual overlap no longer aborts before dispatch"
if grep -q "Consolidated subtasks:" "$RESULTS_DIR/run.out" && ! grep -q "Unsafe parallel decomposition after retry" "$RESULTS_DIR/run.out"; then test_pass; else cat "$RESULTS_DIR/run.out"; test_fail "run still aborted on residual overlap"; fi

test_case "Memory Keeper repair dispatches exactly three subtasks"
count=$(find "$RESULTS_DIR" -maxdepth 1 -name 'tangle-*.prompt' | wc -l | tr -d ' ')
if [[ "$count" -eq 3 ]]; then test_pass; else find "$RESULTS_DIR" -maxdepth 1 -name 'tangle-*.prompt' -print; test_fail "expected 3 dispatched subtasks, got $count"; fi

test_case "Memory Keeper baseline and web scopes are merged into one coding prompt"
if grep -l "Audit existing scaffold" "$RESULTS_DIR"/tangle-*.prompt | xargs grep -l "Build mobile-first accessible" >/dev/null 2>&1; then test_pass; else test_fail "baseline and web work were not merged into one worker"; fi

test_case "Memory Keeper server task remains independent"
server_count=$(grep -l "Implement HTTP server" "$RESULTS_DIR"/tangle-*.prompt | wc -l | tr -d ' ')
if [[ "$server_count" -eq 1 ]]; then test_pass; else test_fail "server task was not preserved as one independent worker"; fi

test_case "Memory Keeper reasoning task remains independent"
reason_count=$(grep -l "Quality validation and handoff evidence" "$RESULTS_DIR"/tangle-*.prompt | wc -l | tr -d ' ')
if [[ "$reason_count" -eq 1 ]] && [[ "$VALIDATION_CALLED" == true ]]; then test_pass; else test_fail "reasoning task or validation gate was not preserved"; fi

test_summary
;;

tangle-overlap-consolidation)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TEST_TMP_DIR="${TEST_TMP_DIR:-/tmp/octopus-tests-$$}"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "tangle overlap consolidation"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"
PLUGIN_DIR="$PROJECT_ROOT"
WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
RESULTS_DIR="$TEST_TMP_DIR/results"
mkdir -p "$WORKSPACE_DIR/apps/web/src" "$WORKSPACE_DIR/apps/server/data" "$RESULTS_DIR"
printf '{}\n' > "$WORKSPACE_DIR/apps/web/package.json"
printf '{}\n' > "$WORKSPACE_DIR/apps/server/package.json"
printf 'x\n' > "$WORKSPACE_DIR/apps/web/src/main.jsx"
printf 'x\n' > "$WORKSPACE_DIR/apps/server/data/seed.json"
git -C "$WORKSPACE_DIR" init -q
git -C "$WORKSPACE_DIR" add .
log() { :; }
# shellcheck source=/dev/null
source "$WORKFLOWS"
PROJECT_ROOT="$WORKSPACE_DIR"

decomposition='1. [CODING] Web baseline — Files: apps/web/package.json, apps/web/src/main.jsx — Task: create the web baseline
2. [CODING] Server — Files: apps/server/package.json, apps/server/data/ — Task: implement the server
3. [CODING] Web integration — Files: apps/web/package.json — Task: wire the web scripts
4. [REASONING] Validate the handoff — Task: review the final handoff'

test_case "consolidates only the connected overlapping coding component"
result=$(tangle_consolidate_overlapping_subtasks "$decomposition")
if [[ "$(tangle_parseable_subtask_count "$result")" -eq 3 ]] &&
   [[ "$(tangle_parseable_coding_subtask_count "$result")" -eq 2 ]] &&
   [[ "$result" == *"create the web baseline; wire the web scripts"* ]] &&
   [[ "$result" == *"implement the server"* ]] &&
   [[ "$result" == *"[REASONING] Validate the handoff"* ]] &&
   tangle_validate_parallel_write_scopes "$result" >/dev/null; then
    test_pass
else
    printf '%s\n' "$result"
    test_fail "connected scopes were not consolidated into a safe decomposition"
fi

test_case "preserves already-disjoint decompositions"
disjoint='1. [CODING] Web — Files: apps/web/package.json — Task: web
2. [CODING] Server — Files: apps/server/package.json — Task: server'
result=$(tangle_consolidate_overlapping_subtasks "$disjoint")
if [[ "$(tangle_parseable_coding_subtask_count "$result")" -eq 2 ]] &&
   [[ "$result" == *"Task: web"* ]] &&
   [[ "$result" == *"Task: server"* ]] &&
   tangle_validate_parallel_write_scopes "$result" >/dev/null; then
    test_pass
else
    test_fail "disjoint decomposition changed unsafely"
fi

test_case "consolidates transitive overlaps as one component"
transitive='1. [CODING] Source — Files: apps/web/src/ — Task: source scope
2. [CODING] Bridge — Files: apps/web/src/main.jsx, apps/web/package.json — Task: bridge scope
3. [CODING] Package — Files: apps/web/package.json — Task: package scope'
result=$(tangle_consolidate_overlapping_subtasks "$transitive")
if [[ "$(tangle_parseable_coding_subtask_count "$result")" -eq 1 ]] &&
   [[ "$result" == *"source scope; bridge scope; package scope"* ]] &&
   tangle_validate_parallel_write_scopes "$result" >/dev/null; then
    test_pass
else
    test_fail "transitive overlap component was not fully consolidated"
fi

test_case "consolidation keeps repeated Task segments on one parseable line"
repeated_task='1. [CODING] First — Files: apps/web/package.json — Task: first segment Task: second segment
2. [CODING] Second — Files: apps/web/package.json — Task: third segment'
result=$(tangle_consolidate_overlapping_subtasks "$repeated_task")
if [[ "$(printf '%s\n' "$result" | wc -l | tr -d ' ')" -eq 1 ]] &&
   [[ "$(tangle_parseable_subtask_count "$result")" -eq 1 ]] &&
   [[ "$result" == *"Task: first segment second segment; third segment"* ]]; then
    test_pass
else
    printf '%s\n' "$result"
    test_fail "repeated Task segments produced a multiline consolidated subtask"
fi

test_case "repairs the exact Memory Keeper residual overlap"
mkdir -p "$WORKSPACE_DIR/apps/web/src" "$WORKSPACE_DIR/apps/server/src" "$WORKSPACE_DIR/apps/server/data" "$WORKSPACE_DIR/docs"
touch "$WORKSPACE_DIR/package.json" "$WORKSPACE_DIR/.env.example" "$WORKSPACE_DIR/.gitignore" "$WORKSPACE_DIR/README.md" \
      "$WORKSPACE_DIR/apps/web/package.json" "$WORKSPACE_DIR/apps/web/src/main.jsx" "$WORKSPACE_DIR/apps/web/src/styles.css" "$WORKSPACE_DIR/apps/web/index.html" \
      "$WORKSPACE_DIR/apps/server/package.json" "$WORKSPACE_DIR/apps/server/src/index.js" "$WORKSPACE_DIR/docs/PRODUCT.md"
memory_keeper='1. [CODING] Baseline contracts and test scaffolding — Files: package.json, .env.example, .gitignore, README.md, apps/web/package.json, apps/server/package.json, docs/PRODUCT.md — Task: Audit existing scaffold, lock npm workspace layout (apps/web + apps/server), add repository scripts (test, build, check, lint), define documented API contract section, deterministic synthetic fixtures, and confirm runtime files are gitignored under apps/server/data.
2. [CODING] Server foundation, invitation, consent, prompts, recording, and memory-card — Files: apps/server/src/index.js, apps/server/data/ — Task: Implement HTTP server with health/readiness, JSON error envelope, MIME allowlist, upload limits, MediaStorage interface with local filesystem implementation, file-backed persistence for FamilySpace/Invitation/ConsentRecord/StoryPrompt/Recording/MemoryCard, invitation lifecycle, versioned consent, one-prompt-at-a-time gating, deterministic next-topic suggestion, multipart upload with validation, playback retrieval, deterministic memory-card generation behind interface, idempotent deletion with safe-repeat semantics, and invalid-transition guard tests.
3. [CODING] Web application flow — Files: apps/web/src/main.jsx, apps/web/src/styles.css, apps/web/index.html, apps/web/package.json — Task: Build mobile-first accessible inviter→storyteller→review flow with API client, state machine, MediaRecorder with pause/resume/discard/save, upload progress/retry, unsupported-browser fallback, playback, deletion confirmation, reduced-motion behavior, and keyboard-visible focus.
4. [REASONING] Quality validation and handoff evidence — Task: Run unit, integration, and browser tests (happy path + deletion + unsupported-recording + failed-upload recovery), execute npm test / npm run check / production web build, verify zero external services or secrets, confirm git status is clean outside runtime path, and produce final acceptance checklist with architecture summary, changed components, artifact paths, and documented limitations.'
result=$(tangle_consolidate_overlapping_subtasks "$memory_keeper")
if [[ "$(tangle_parseable_subtask_count "$result")" -eq 3 ]] &&
   [[ "$(tangle_parseable_coding_subtask_count "$result")" -eq 2 ]] &&
   [[ "$result" == *"Audit existing scaffold"* ]] &&
   [[ "$result" == *"Build mobile-first accessible"* ]] &&
   [[ "$result" == *"Implement HTTP server"* ]] &&
   [[ "$result" == *"[REASONING] Quality validation and handoff evidence"* ]] &&
   tangle_validate_parallel_write_scopes "$result" >/dev/null; then
    test_pass
else
    printf '%s\n' "$result"
    test_fail "exact Memory Keeper decomposition was not repaired safely"
fi

test_summary
;;

tangle-reconsideration-json-v1)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$ROOT/scripts/lib/dispatch.sh"
source "$ROOT/scripts/lib/workflows.sh"
log_file="$TEST_TMP_DIR/reconsideration-json.log"
log() { printf '%s %s\n' "$1" "$2" >> "$log_file"; }
test_suite "tangle reconsideration JSON v1 contract"

adequacy=$'VERDICT: FAIL\nREASONS:\n- missing ownership\nSCOPE_REVIEW:\n- ADD_WRITE: app/build.gradle.kts — own build file\n- MOVE_TO_READS: docs/plan.md — context only'
expected="$(tangle_reconsideration_expected_scope_review_json "$adequacy")"
export TANGLE_RECONSIDERATION_EXPECTED_SCOPE_REVIEW_JSON="$expected"
valid='{"schema_version":1,"decisions":[{"action":"add_write","path":"app/build.gradle.kts","decision":"accept","reason":"The build task owns this file."},{"action":"move_to_reads","path":"docs/plan.md","decision":"accept","reason":"The plan is context only."}],"decomposition":{"schema_version":1,"subtasks":[{"id":1,"kind":"reasoning","title":"Audit","reads":["docs/plan.md"],"files":[],"creates":[],"task":"Audit the contract."},{"id":2,"kind":"coding","title":"Implement","reads":["docs/plan.md"],"files":["app/build.gradle.kts"],"creates":[],"task":"Implement and test."}]}}'

test_case "valid reconsideration JSON v1 is accepted with exact coverage"
if tangle_reconsideration_response_valid "$valid"; then test_pass; else test_fail "valid reconsideration rejected"; fi

test_case "nested decomposition renders into existing wire format"
wire="$(tangle_reconsideration_subtasks "$valid")"
if tangle_decomposition_wire_output_usable "$wire" && [[ "$wire" == *"2. [CODING] Implement"* && "$wire" == *"Files: app/build.gradle.kts"* ]]; then test_pass; else test_fail "nested decomposition did not render: $wire"; fi

test_case "decisions render human-readable adjudication"
decisions="$(tangle_reconsideration_decisions "$valid")"
if [[ "$decisions" == *"ACCEPT ADD_WRITE: app/build.gradle.kts"* && "$decisions" == *"ACCEPT MOVE_TO_READS: docs/plan.md"* ]]; then test_pass; else test_fail "decision rendering wrong: $decisions"; fi

test_case "missing adequacy recommendation fails coverage"
missing='{"schema_version":1,"decisions":[{"action":"add_write","path":"app/build.gradle.kts","decision":"accept","reason":"Own it."}],"decomposition":{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Implement","reads":[],"files":["app/build.gradle.kts"],"creates":[],"task":"Implement."}]}}'
if tangle_reconsideration_response_valid "$missing"; then test_fail "missing recommendation accepted"; else test_pass; fi

test_case "extra recommendation identity fails coverage"
extra='{"schema_version":1,"decisions":[{"action":"add_write","path":"app/build.gradle.kts","decision":"accept","reason":"Own it."},{"action":"move_to_reads","path":"docs/plan.md","decision":"accept","reason":"Context."},{"action":"remove_write","path":"src/extra.ts","decision":"reject","reason":"Not requested."}],"decomposition":{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Implement","reads":[],"files":["app/build.gradle.kts"],"creates":[],"task":"Implement."}]}}'
if tangle_reconsideration_response_valid "$extra"; then test_fail "extra recommendation accepted"; else test_pass; fi

test_case "duplicate decision identity fails closed"
dupe='{"schema_version":1,"decisions":[{"action":"add_write","path":"app/build.gradle.kts","decision":"accept","reason":"One."},{"action":"add_write","path":"app/build.gradle.kts","decision":"reject","reason":"Two."},{"action":"move_to_reads","path":"docs/plan.md","decision":"accept","reason":"Context."}],"decomposition":{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Implement","reads":[],"files":["app/build.gradle.kts"],"creates":[],"task":"Implement."}]}}'
if tangle_reconsideration_response_valid "$dupe"; then test_fail "duplicate decision accepted"; else test_pass; fi

test_case "invalid nested decomposition fails closed"
bad_nested='{"schema_version":1,"decisions":[{"action":"add_write","path":"app/build.gradle.kts","decision":"accept","reason":"Own."},{"action":"move_to_reads","path":"docs/plan.md","decision":"accept","reason":"Context."}],"decomposition":{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Bad","reads":[],"files":[],"creates":[],"task":"No write scope."}]}}'
if tangle_reconsideration_response_valid "$bad_nested"; then test_fail "invalid nested decomposition accepted"; else test_pass; fi

test_case "glob decision path fails closed"
bad_glob='{"schema_version":1,"decisions":[{"action":"add_write","path":"app/**","decision":"accept","reason":"Too broad."}],"decomposition":{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Implement","reads":[],"files":["app/build.gradle.kts"],"creates":[],"task":"Implement."}]}}'
export TANGLE_RECONSIDERATION_EXPECTED_SCOPE_REVIEW_JSON='[{"action":"add_write","path":"app/**"}]'
if tangle_reconsideration_json_output_usable "$bad_glob"; then test_fail "glob decision accepted"; else test_pass; fi
export TANGLE_RECONSIDERATION_EXPECTED_SCOPE_REVIEW_JSON="$expected"

test_case "whitespace-only decision reason fails closed"
blank_reason='''{"schema_version":1,"decisions":[{"action":"add_write","path":"app/build.gradle.kts","decision":"accept","reason":"   "},{"action":"move_to_reads","path":"docs/plan.md","decision":"accept","reason":"Context."}],"decomposition":{"schema_version":1,"subtasks":[{"id":1,"kind":"coding","title":"Implement","reads":[],"files":["app/build.gradle.kts"],"creates":[],"task":"Implement."}]}}'''
if tangle_reconsideration_json_output_usable "$blank_reason"; then test_fail "blank reason accepted"; else test_pass; fi

test_case "fenced JSON is accepted"
fenced=$'```json\n'"$valid"$'\n```'
if tangle_reconsideration_response_valid "$fenced"; then test_pass; else test_fail "fenced JSON rejected"; fi

test_case "legacy textual reconsideration remains accepted but deprecated"
legacy=$'DECISIONS:\n- ACCEPT ADD_WRITE: app/build.gradle.kts — legacy\nDECOMPOSITION:\n1. [CODING] Legacy — Files: app/build.gradle.kts — Task: implement'
: > "$log_file"
if tangle_reconsideration_response_valid "$legacy" && tangle_reconsideration_decisions "$legacy" >/dev/null && grep -q 'Deprecated Tangle textual reconsideration compatibility path used' "$log_file"; then test_pass; else test_fail "legacy reconsideration compatibility missing"; fi

test_case "reconsideration budget widens researcher only when scoped env is set"
export OCTOPUS_CONTEXT_BUDGET=12000 OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=1024 OCTOPUS_CONTEXT_OVERHEAD_TOKENS=512 OCTOPUS_OVERSIZE_STRATEGY=fail
probe=$(printf 'x%.0s' {1..30000})
unset OCTOPUS_TANGLE_RECONSIDERATION_CONTEXT_BUDGET_RATIO
base=0; enforce_context_budget "$probe" researcher codex tangle >/dev/null 2>&1 || base=$?
export OCTOPUS_TANGLE_RECONSIDERATION_CONTEXT_BUDGET_RATIO=90
unmarked=0; enforce_context_budget "$probe" researcher codex tangle >/dev/null 2>&1 || unmarked=$?
export TANGLE_RECONSIDERATION_ACTIVE=1
wide=0; enforce_context_budget "$probe" researcher codex tangle >/dev/null 2>&1 || wide=$?
unset TANGLE_RECONSIDERATION_ACTIVE OCTOPUS_TANGLE_RECONSIDERATION_CONTEXT_BUDGET_RATIO OCTOPUS_CONTEXT_BUDGET OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS OCTOPUS_CONTEXT_OVERHEAD_TOKENS OCTOPUS_OVERSIZE_STRATEGY
if [[ "$base" -ne 0 && "$unmarked" -ne 0 && "$wide" -eq 0 ]]; then test_pass; else test_fail "reconsideration budget not scoped correctly: base=$base unmarked=$unmarked wide=$wide"; fi

test_case "invalid reconsideration ratio fails closed"
export OCTOPUS_CONTEXT_BUDGET=12000 OCTOPUS_TANGLE_RECONSIDERATION_CONTEXT_BUDGET_RATIO=101 OCTOPUS_OVERSIZE_STRATEGY=fail TANGLE_RECONSIDERATION_ACTIVE=1
status=0; enforce_context_budget small researcher codex tangle >/dev/null 2>&1 || status=$?
unset OCTOPUS_CONTEXT_BUDGET OCTOPUS_TANGLE_RECONSIDERATION_CONTEXT_BUDGET_RATIO OCTOPUS_OVERSIZE_STRATEGY TANGLE_RECONSIDERATION_ACTIVE
[[ "$status" -ne 0 ]] && test_pass || test_fail "ratio above 100 accepted"

unset TANGLE_RECONSIDERATION_EXPECTED_SCOPE_REVIEW_JSON
test_case "reconsideration guidance spells out the subtask schema"
guidance="$(tangle_reconsideration_json_contract_guidance)"
if [[ "$guidance" == *'"id":1'* && "$guidance" == *'"kind":"coding"'* && "$guidance" == *'"creates":[]'* && "$guidance" == *'kind is exactly "coding" or "reasoning"'* && "$guidance" == *'contiguous ids starting at 1'* ]]; then test_pass; else test_fail "guidance omits the subtask schema: $guidance"; fi

test_case "reconsideration wraps one raw contract and protects both final rules"
protected_guidance="$(octo_json_contract_block "$guidance")"
if [[ "$protected_guidance" == *'- preserve the original deliverable and keep coding scopes disjoint.'* &&
      "$protected_guidance" == *'- do not emit Markdown, prose before/after JSON, DECISIONS:/DECOMPOSITION: text, or globs.'* &&
      "$protected_guidance" != *OCTOPUS_TRUSTED_JSON_CONTRACT_* ]]; then
  test_pass
else
  test_fail "reconsideration lost its final rules or retained a nested marker"
fi

test_case "budget fitting retains complete reconsideration guidance without transport markers"
export OCTOPUS_CONTEXT_BUDGET=3000 OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS=0 OCTOPUS_CONTEXT_OVERHEAD_TOKENS=0 OCTOPUS_OVERSIZE_STRATEGY=truncate
fitted_guidance="$(enforce_context_budget "$(printf 'context %.0s' {1..4000})
$guidance" "" codex tangle)"
if [[ "$fitted_guidance" == *"$protected_guidance"* && "$fitted_guidance" != *OCTOPUS_TRUSTED_JSON_CONTRACT_* ]]; then
  test_pass
else
  test_fail "fitting lost the final reconsideration rules or exposed markers"
fi
unset OCTOPUS_CONTEXT_BUDGET OCTOPUS_CONTEXT_OUTPUT_RESERVE_TOKENS OCTOPUS_CONTEXT_OVERHEAD_TOKENS OCTOPUS_OVERSIZE_STRATEGY

test_case "subtasks keyed by type instead of kind fail closed"
type_keyed='{"schema_version":1,"decisions":[{"action":"add_write","path":"app/build.gradle.kts","decision":"accept","reason":"Own."},{"action":"move_to_reads","path":"docs/plan.md","decision":"accept","reason":"Context."}],"decomposition":{"schema_version":1,"subtasks":[{"id":1,"type":"coding","title":"Implement","reads":[],"files":["app/build.gradle.kts"],"creates":[],"task":"Implement."}]}}'
if tangle_reconsideration_response_valid "$type_keyed"; then test_fail "type-keyed subtask accepted"; else test_pass; fi

test_summary
;;

tangle-subtask-context)
# Regression checks for /octo:develop subtask prompt context preservation.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "tangle subtask context preservation"

# These tests exercise tangle dispatch/validation behavior, not contextual review.
export OCTOPUS_TANGLE_CODE_REVIEW=false

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/testing.sh"
# shellcheck source=/dev/null
source "$WORKFLOWS"

CYAN=""
GREEN=""
MAGENTA=""
NC=""
TMUX_MODE=false
DRY_RUN=false
SUPPORTS_PARALLEL_FILE_SAFETY=false
RESULTS_DIR="$TEST_TMP_DIR/tangle-subtask-context"
LOGS_DIR="$RESULTS_DIR/logs"
WORKSPACE_DIR="$RESULTS_DIR/workspace"
CAPTURE_DIR="$RESULTS_DIR/captured-prompts"
rm -rf "$RESULTS_DIR"
mkdir -p "$WORKSPACE_DIR/.octo/agents" "$CAPTURE_DIR"

log() { :; }
octopus_phase_banner() { :; }
display_workflow_cost_estimate() { return 0; }
reset_provider_lockouts() { :; }
design_review_ceremony() { :; }
fleet_dispatch_begin() { :; }
fleet_dispatch_end() { :; }
validate_tangle_results() { :; }

test_case "repository context preserves declared Files scope as exclusive write authority"
repo_context="$(tangle_build_repo_context_block '[CODING] Demo — Files: scripts/lib/workflows.sh — Task: inspect related files')"
if [[ "$repo_context" == *"Files: clause is the only write authority"* ]] &&
   [[ "$repo_context" == *"Never edit a resolved file"* ]] &&
   [[ "$repo_context" != *"Prefer the resolved files"* ]]; then
    test_pass
else
    test_fail "repository context still conflicts with the exclusive write-scope contract"
fi

test_case "subtask prompt builder validates required inputs"
set +e
empty_prompt_error=$(build_tangle_subtask_prompt "" "1. [CODING] Files: README.md" 2>&1 >/dev/null)
empty_prompt_status=$?
set -e
if [[ "$empty_prompt_status" -eq 64 && "$empty_prompt_error" == *"original task is required"* ]]; then
    test_pass
else
    test_fail "expected original-task validation failure; status=$empty_prompt_status output=$empty_prompt_error"
fi

run_agent_sync() {
    if [[ "${OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED:-}" == "tangle-decomposition-adequacy" ]]; then
        printf '%s\n' 'VERDICT: PASS' 'SCOPE_REVIEW: NONE' 'REASONS: fixture decomposition covers the requested template work'
        return 0
    fi
    cat <<'EOF'
1. [CODING] Template polish. Files: src/lib/templates/NA10_HANDLE_SILENCE.ts — Task: polish the template
2. [REASONING] Integration review — Task: review the implementation handoff
EOF
}

spawn_agent_capture_pid() {
    local _agent="$1"
    local prompt="$2"
    local task_id="$3"
    printf '%s' "$prompt" > "$CAPTURE_DIR/${task_id}.prompt"
    printf '0\n' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
    printf '12345\n'
}

original_prompt="Update src/lib/templates/NA10_HANDLE_SILENCE.ts and src/lib/templates/NA20_REQUEST_MISSING_INFO.ts. Do not modify src/lib/render/renderEmailTemplate.ts."

tangle_develop "$original_prompt" >/dev/null

prompt_files=("$CAPTURE_DIR"/*.prompt)
if [[ ! -e "${prompt_files[0]}" ]]; then
    captured_prompts=""
else
    captured_prompts="$(cat "${prompt_files[@]}")"
fi

test_case "captures exactly one prompt per decomposed subtask"
if [[ ${#prompt_files[@]} -eq 2 && -e "${prompt_files[0]}" && -e "${prompt_files[1]}" ]]; then
    test_pass
else
    test_fail "expected exactly 2 captured prompts, got ${#prompt_files[@]}"
fi

test_case "subtask prompts include original task context"
if [[ "$captured_prompts" == *"Original task context:"* ]] && \
   [[ "$captured_prompts" == *"src/lib/templates/NA10_HANDLE_SILENCE.ts"* ]] && \
   [[ "$captured_prompts" == *"src/lib/templates/NA20_REQUEST_MISSING_INFO.ts"* ]]; then
    test_pass
else
    test_fail "spawned subtasks did not receive the original task context and explicit file targets"
fi

test_case "subtask prompts preserve original forbidden changes"
if [[ "$captured_prompts" == *"Do not modify src/lib/render/renderEmailTemplate.ts"* ]]; then
    test_pass
else
    test_fail "spawned subtasks did not receive the original forbidden-change constraint"
fi

test_case "subtask prompts still include the assigned subtask"
if [[ "$captured_prompts" == *"Assigned subtask:"* ]] && \
   [[ "$captured_prompts" == *"Template polish"* ]] && \
   [[ "$captured_prompts" == *"Integration review"* ]]; then
    test_pass
else
    test_fail "spawned prompts lost the assigned subtask text"
fi

test_case "coding subtask prompts require direct edits and integration evidence"
if [[ "$captured_prompts" == *"edit the repository files directly"* ]] && \
   [[ "$captured_prompts" == *"exclusive write-scope authority"* ]] && \
   [[ "$captured_prompts" == *"Tests alone are not integration evidence"* ]] && \
   [[ "$captured_prompts" == *"## Worktree Changes"* ]] && \
   [[ "$captured_prompts" == *"## Integration Evidence"* ]]; then
    test_pass
else
    test_fail "spawned prompts did not require direct worktree edits and integration evidence"
fi

test_case "subtask prompts deny persistent migration application by default"
if [[ "$captured_prompts" == *"Do not apply, push, repair, or mark database migrations"* \
   && "$captured_prompts" == *"Never rename, delete, or rewrite a migration after any database has applied its version"* ]]; then
    test_pass
else
    test_fail "default subtask prompt omitted migration immutability policy"
fi

test_case "explicit database-apply authorization preserves the history consistency contract"
OCTOPUS_TANGLE_ALLOW_DB_APPLY=true
authorized_prompt=$(build_tangle_subtask_prompt \
    "Implement supabase/migrations/20260813130000_example.sql" \
    "1. [CODING] Files: supabase/migrations/20260813130000_example.sql")
unset OCTOPUS_TANGLE_ALLOW_DB_APPLY
if [[ "$authorized_prompt" == *"External migration application is explicitly authorized"* \
   && "$authorized_prompt" == *"prove the applied history still matches the files on disk"* ]]; then
    test_pass
else
    test_fail "authorized migration prompt dropped the consistency requirement"
fi

test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
