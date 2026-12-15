#!/usr/bin/env bash
# Fixture variables are consumed by sourced runtime code.
# shellcheck disable=SC2034
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'tangle-worktree-evidence
        tangle-outcome-reporting
        tangle-verification-only
        tangle-verification-signals' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
tangle-worktree-evidence)
# Regression checks for /octo:develop worktree-change validation.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "tangle worktree change evidence"

TEST_TMP_DIR="${TEST_TMP_DIR:-/tmp/octopus-tests-$$}"
RESULTS_DIR="$TEST_TMP_DIR/tangle-worktree-evidence-results"
REPO_DIR="$TEST_TMP_DIR/tangle-worktree-evidence-repo"
rm -rf "$RESULTS_DIR" "$REPO_DIR"
mkdir -p "$RESULTS_DIR" "$REPO_DIR"

GREEN=""
RED=""
YELLOW=""
DIM=""
NC=""
_BOX_TOP=""
_BOX_BOT=""
QUALITY_THRESHOLD=70
MAX_QUALITY_RETRIES=0
LOOP_UNTIL_APPROVED=false
OCTOPUS_ANTISYCOPHANCY=false

log() { :; }
record_task_metric() { :; }
write_structured_decision() { :; }
evaluate_quality_branch() { echo "proceed"; }
run_file_validation() { :; }
run_agent_sync() { echo "GENUINELY_CLEAN_TEST"; }
get_gate_threshold() { echo 70; }

source "$PROJECT_ROOT/scripts/lib/testing.sh"

test_case "Supabase migration consistency helper is available"
if declare -F tangle_check_supabase_migration_history >/dev/null 2>&1; then
    test_pass
else
    test_fail "tangle_check_supabase_migration_history is missing"
    tangle_check_supabase_migration_history() { return 127; }
fi

write_success_result() {
    local path="$1"
    local body="$2"
    cat > "$path" <<EOF
# Agent: codex
# Task ID: tangle-evidence-0
# Phase: tangle

## Output
$body

## Status: SUCCESS
EOF
}

write_failed_result() {
    local path="$1"
    local body="$2"
    cat > "$path" <<EOF
# Agent: codex
# Task ID: tangle-evidence-0
# Phase: tangle

## Output
$body

## Status: FAILED (Empty output)
EOF
}

git -C "$REPO_DIR" init -q
git -C "$REPO_DIR" config user.email test@example.com
git -C "$REPO_DIR" config user.name "Octopus Test"
printf 'base\n' > "$REPO_DIR/README.md"
git -C "$REPO_DIR" add README.md
git -C "$REPO_DIR" commit -q -m init

test_case "snapshot worktree detection falls back to pwd when PROJECT_ROOT is invalid"
if (
    cd "$REPO_DIR" || exit 1
    touch fallback.txt
    snapshot_output=$(PROJECT_ROOT="$TEST_TMP_DIR/missing-project-root" snapshot_tangle_worktree_paths)
    rm -f fallback.txt
    [[ "$snapshot_output" == *"fallback.txt"* ]]
); then
    test_pass
else
    test_fail "snapshot_tangle_worktree_paths ignored pwd fallback when PROJECT_ROOT was invalid"
fi

test_case "snapshot fallback resolves to git top-level from a subdirectory"
if (
    cd "$REPO_DIR" || exit 1
    mkdir -p src/app
    touch root-only.txt
    snapshot_output=$(
        cd src/app
        PROJECT_ROOT="$TEST_TMP_DIR/missing-project-root" snapshot_tangle_worktree_paths
    )
    rm -f root-only.txt
    [[ "$snapshot_output" == *"root-only.txt"* ]]
); then
    test_pass
else
    test_fail "snapshot_tangle_worktree_paths did not resolve fallback to the git top-level"
fi

test_case "snapshot honors existing non-git PROJECT_ROOT instead of unrelated pwd repo"
if (
    cd "$REPO_DIR" || exit 1
    mkdir -p "$TEST_TMP_DIR/not-a-repo"
    touch unrelated-repo-change.txt
    snapshot_output=$(PROJECT_ROOT="$TEST_TMP_DIR/not-a-repo" snapshot_tangle_worktree_paths)
    rm -f unrelated-repo-change.txt
    [[ -z "$snapshot_output" ]]
); then
    test_pass
else
    test_fail "snapshot_tangle_worktree_paths used cwd repo despite explicit non-git PROJECT_ROOT"
fi

test_case "committed changes remain visible against the immutable start HEAD"
if (
    cd "$REPO_DIR" || exit 1
    export PROJECT_ROOT="$REPO_DIR"
    before="$RESULTS_DIR/before-committed.txt"
    snapshot_tangle_worktree_paths > "$before"
    baseline_head=$(git rev-parse HEAD)
    printf 'out of scope\n' > committed-out-of-scope.txt
    git add committed-out-of-scope.txt
    git commit -qm "worker commit"
    changes=$(check_tangle_worktree_changes "$before" "$baseline_head")
    [[ "$changes" == *"committed-out-of-scope.txt"* ]]
); then
    test_pass
else
    test_fail "committed changes disappeared from final worktree evidence"
fi

test_case "staged symlink replacement remains visible after the path was in the baseline snapshot"
if (
    cd "$REPO_DIR" || exit 1
    export PROJECT_ROOT="$REPO_DIR"
    printf '%s\n' 'outside' > staged-target.txt
    ln -s staged-target.txt staged-link
    git add staged-target.txt staged-link
    before_paths="$RESULTS_DIR/before-staged-link-paths.txt"
    before_state="$RESULTS_DIR/before-staged-link-state.txt"
    snapshot_tangle_worktree_paths > "$before_paths"
    snapshot_tangle_worktree_state > "$before_state"
    rm staged-link
    printf '%s\n' 'replacement' > staged-link
    changes=$(check_tangle_worktree_changes "$before_paths" "" "$before_state")
    [[ "$changes" == *"staged-link"* ]]
); then
    test_pass
else
    test_fail "staged symlink replacement disappeared from final worktree evidence"
fi

test_case "implementation prompt with no worktree change fails validation"
if (
    cd "$REPO_DIR" || exit 1
    snapshot_tangle_worktree_paths > "$RESULTS_DIR/before-empty.txt"
    write_success_result "$RESULTS_DIR/codex-tangle-evidence-empty.md" \
        "Implemented src/app/page.tsx conceptually; no files changed."
    # shellcheck disable=SC2097,SC2098
    if RESULTS_DIR="$RESULTS_DIR" validate_tangle_results "evidence-empty" "Implement the app change in src/app/page.tsx" "$RESULTS_DIR/before-empty.txt" >/dev/null 2>&1; then
        exit 1
    fi
    grep -q "Missing Worktree Changes" "$RESULTS_DIR/tangle-validation-evidence-empty.md"
); then
    test_pass
else
    test_fail "validation passed despite no worktree changes"
fi

test_case "runtime-only .claude-octopus changes do not satisfy implementation evidence"
if (
    cd "$REPO_DIR" || exit 1
    PROJECT_ROOT="$REPO_DIR"
    export PROJECT_ROOT
    rm -f "$RESULTS_DIR"/codex-tangle-evidence-*.md "$RESULTS_DIR"/tangle-validation-evidence-*.md
    snapshot_tangle_worktree_paths > "$RESULTS_DIR/before-runtime-only.txt"
    mkdir -p .claude-octopus
    printf 'runtime\n' > .claude-octopus/state.json
    write_success_result "$RESULTS_DIR/codex-tangle-evidence-runtime-only.md" \
        "Implemented src/app/page.tsx conceptually; runtime metadata changed."
    # shellcheck disable=SC2097,SC2098
    if RESULTS_DIR="$RESULTS_DIR" validate_tangle_results "evidence-runtime-only" "Implement the app change in src/app/page.tsx" "$RESULTS_DIR/before-runtime-only.txt" >/dev/null 2>&1; then
        exit 1
    fi
    grep -q "Missing Worktree Changes" "$RESULTS_DIR/tangle-validation-evidence-runtime-only.md"
); then
    test_pass
else
    test_fail "runtime-only .claude-octopus change satisfied implementation worktree evidence"
fi

test_case "blocker output with SUCCESS status fails validation"
if (
    cd "$REPO_DIR" || exit 1
    rm -f "$RESULTS_DIR"/codex-tangle-evidence-*.md "$RESULTS_DIR"/tangle-validation-evidence-*.md
    snapshot_tangle_worktree_paths > "$RESULTS_DIR/before-blocker.txt"
    write_success_result "$RESULTS_DIR/codex-tangle-evidence-blocker.md" \
        "## Blocker Report
Cannot complete the assigned subtask because all shell commands are blocked by Landlock sandbox and no write tools are available."
    # shellcheck disable=SC2097,SC2098
    if RESULTS_DIR="$RESULTS_DIR" validate_tangle_results "evidence-blocker" "Implement the app change in src/app/page.tsx" "$RESULTS_DIR/before-blocker.txt" >/dev/null 2>&1; then
        exit 1
    fi
    grep -q "Quality Gate: FAILED" "$RESULTS_DIR/tangle-validation-evidence-blocker.md" && \
    grep -q "Failed: 1/1 result files" "$RESULTS_DIR/tangle-validation-evidence-blocker.md"
); then
    test_pass
else
    test_fail "blocker output marked SUCCESS passed validation"
fi

test_case "implementation prompt with new worktree path passes validation"
if (
    cd "$REPO_DIR" || exit 1
    rm -f "$RESULTS_DIR"/codex-tangle-evidence-*.md "$RESULTS_DIR"/tangle-validation-evidence-*.md
    snapshot_tangle_worktree_paths > "$RESULTS_DIR/before-change.txt"
    mkdir -p src/app
    printf 'export default function Page() { return null }\n' > src/app/page.tsx
    write_success_result "$RESULTS_DIR/codex-tangle-evidence-change.md" \
        "Changed src/app/page.tsx and wired the page."
    # shellcheck disable=SC2097,SC2098
    RESULTS_DIR="$RESULTS_DIR" validate_tangle_results "evidence-change" "Implement the app change in src/app/page.tsx" "$RESULTS_DIR/before-change.txt" >/dev/null 2>&1
    grep -q "src/app/page.tsx" "$RESULTS_DIR/tangle-validation-evidence-change.md"
); then
    test_pass
else
    test_fail "validation failed despite a new worktree path"
fi

test_case "applied Supabase migration missing from disk fails validation"
if (
    cd "$REPO_DIR" || exit 1
    PROJECT_ROOT="$REPO_DIR"
    export PROJECT_ROOT
    rm -f "$RESULTS_DIR"/codex-tangle-evidence-*.md "$RESULTS_DIR"/tangle-validation-evidence-*.md
    mkdir -p supabase/migrations "$TEST_TMP_DIR/supabase-bin"
    snapshot_tangle_worktree_paths > "$RESULTS_DIR/before-migration-mismatch.txt"
    printf '%s\n' '-- replacement migration' > supabase/migrations/20260813130000_replacement.sql
    cat > "$TEST_TMP_DIR/supabase-bin/supabase" <<'MOCK_SUPABASE'
#!/usr/bin/env bash
if [[ "$*" == "migration list --local" ]]; then
    case "${SUPABASE_LIST_FIXTURE:-mismatch}" in
        aligned)
            printf '%s\n' \
                '        LOCAL      │     REMOTE     │     TIME (UTC)' \
                '  20260813130000   │ 20260813130000 │ 2026-08-13 13:00:00'
            ;;
        empty) : ;;
        *)
            printf '%s\n' \
                '        LOCAL      │     REMOTE     │     TIME (UTC)' \
                '                   │ 20260813120500 │ 2026-08-13 12:05:00' \
                '  20260813130000   │                │ 2026-08-13 13:00:00'
            ;;
    esac
fi
MOCK_SUPABASE
    chmod +x "$TEST_TMP_DIR/supabase-bin/supabase"
    write_success_result "$RESULTS_DIR/codex-tangle-evidence-migration.md" \
        "Added supabase/migrations/20260813130000_replacement.sql and verified the schema."
    # shellcheck disable=SC2097,SC2098
    if PATH="$TEST_TMP_DIR/supabase-bin:$PATH" RESULTS_DIR="$RESULTS_DIR" \
        validate_tangle_results "evidence-migration" \
        "Implement the database migration" \
        "$RESULTS_DIR/before-migration-mismatch.txt" >/dev/null 2>&1; then
        exit 1
    fi
    grep -q "Migration History: FAILED" "$RESULTS_DIR/tangle-validation-evidence-migration.md" && \
    grep -q "20260813120500" "$RESULTS_DIR/tangle-validation-evidence-migration.md"
); then
    test_pass
else
    test_fail "validation accepted migration history that no longer exists on disk"
fi

test_case "aligned Supabase migration history passes the read-only gate"
if (
    cd "$REPO_DIR" || exit 1
    PROJECT_ROOT="$REPO_DIR"
    export PROJECT_ROOT
    PATH="$TEST_TMP_DIR/supabase-bin:$PATH"
    SUPABASE_LIST_FIXTURE=aligned
    export PATH SUPABASE_LIST_FIXTURE
    tangle_check_supabase_migration_history \
        "supabase/migrations/20260813130000_replacement.sql" >/dev/null
); then
    test_pass
else
    test_fail "matching local migration history was rejected"
fi

test_case "empty Supabase migration output is not accepted as proof"
if (
    cd "$REPO_DIR" || exit 1
    PROJECT_ROOT="$REPO_DIR"
    export PROJECT_ROOT
    PATH="$TEST_TMP_DIR/supabase-bin:$PATH"
    SUPABASE_LIST_FIXTURE=empty
    export PATH SUPABASE_LIST_FIXTURE
    ! tangle_check_supabase_migration_history \
        "supabase/migrations/20260813130000_replacement.sql" >/dev/null
); then
    test_pass
else
    test_fail "empty migration history was treated as consistent"
fi

test_case "changed migrations are checked regardless of prompt classification"
if (
    cd "$REPO_DIR" || exit 1
    PROJECT_ROOT="$REPO_DIR"
    export PROJECT_ROOT
    rm -f "$RESULTS_DIR"/codex-tangle-evidence-*.md "$RESULTS_DIR"/tangle-validation-evidence-*.md
    snapshot_tangle_worktree_paths > "$RESULTS_DIR/before-unclassified-migration.txt"
    printf '%s\n' '-- migration from an unclassified prompt' > supabase/migrations/20260813140000_unclassified.sql
    write_success_result "$RESULTS_DIR/codex-tangle-evidence-unclassified-migration.md" \
        "Assessed database integrity and left a migration artifact."
    # shellcheck disable=SC2097,SC2098
    if PATH="$TEST_TMP_DIR/supabase-bin:$PATH" RESULTS_DIR="$RESULTS_DIR" \
        validate_tangle_results "evidence-unclassified-migration" \
        "Assess database integrity" \
        "$RESULTS_DIR/before-unclassified-migration.txt" >/dev/null 2>&1; then
        exit 1
    fi
    grep -q "Migration History: FAILED" \
        "$RESULTS_DIR/tangle-validation-evidence-unclassified-migration.md"
); then
    test_pass
else
    test_fail "migration history gate depended on prompt classification instead of the diff"
fi

test_case "explicit unverified-migration override records the skipped gate"
if (
    cd "$REPO_DIR" || exit 1
    PROJECT_ROOT="$REPO_DIR"
    export PROJECT_ROOT
    rm -f "$RESULTS_DIR"/codex-tangle-evidence-*.md "$RESULTS_DIR"/tangle-validation-evidence-*.md
    snapshot_tangle_worktree_paths > "$RESULTS_DIR/before-unverified-override.txt"
    printf '%s\n' '-- explicitly unverified migration' > supabase/migrations/20260813150000_unverified.sql
    write_success_result "$RESULTS_DIR/codex-tangle-evidence-unverified-override.md" \
        "Added supabase/migrations/20260813150000_unverified.sql."
    # shellcheck disable=SC2097,SC2098
    PATH="$TEST_TMP_DIR/supabase-bin:$PATH" SUPABASE_LIST_FIXTURE=empty \
        OCTOPUS_TANGLE_ALLOW_UNVERIFIED_MIGRATIONS=true RESULTS_DIR="$RESULTS_DIR" \
        validate_tangle_results "evidence-unverified-override" \
        "Implement supabase/migrations/20260813150000_unverified.sql" \
        "$RESULTS_DIR/before-unverified-override.txt" >/dev/null 2>&1
    grep -q "Migration History: SKIPPED BY EXPLICIT OVERRIDE" \
        "$RESULTS_DIR/tangle-validation-evidence-unverified-override.md"
); then
    test_pass
else
    test_fail "explicit unverified migration override did not bypass and record the unavailable history gate"
fi

test_case "analysis prompt does not require worktree changes"
if (
    cd "$REPO_DIR" || exit 1
    rm -f "$RESULTS_DIR"/codex-tangle-evidence-*.md "$RESULTS_DIR"/tangle-validation-evidence-*.md
    snapshot_tangle_worktree_paths > "$RESULTS_DIR/before-analysis.txt"
    write_success_result "$RESULTS_DIR/codex-tangle-evidence-analysis.md" \
        "Architecture analysis only."
    # shellcheck disable=SC2097,SC2098
    RESULTS_DIR="$RESULTS_DIR" validate_tangle_results "evidence-analysis" "Analyze architecture tradeoffs" "$RESULTS_DIR/before-analysis.txt" >/dev/null 2>&1
    grep -q "Not required for this prompt." "$RESULTS_DIR/tangle-validation-evidence-analysis.md"
); then
    test_pass
else
    test_fail "analysis prompt unexpectedly required worktree changes"
fi

test_case "failed quality gate writes validation report before abort"
if (
    cd "$REPO_DIR" || exit 1
    rm -f "$RESULTS_DIR"/codex-tangle-evidence-*.md "$RESULTS_DIR"/tangle-validation-evidence-*.md
    snapshot_tangle_worktree_paths > "$RESULTS_DIR/before-abort.txt"
    write_failed_result "$RESULTS_DIR/codex-tangle-evidence-abort.md" \
        "Provider produced no usable implementation."
    evaluate_quality_branch() { echo "abort"; }
    # shellcheck disable=SC2097,SC2098
    if RESULTS_DIR="$RESULTS_DIR" validate_tangle_results "evidence-abort" "Implement the app change in src/app/page.tsx" "$RESULTS_DIR/before-abort.txt" >/dev/null 2>&1; then
        exit 1
    fi
    grep -q "### Quality Gate: FAILED" "$RESULTS_DIR/tangle-validation-evidence-abort.md" && \
    grep -q "Decision Branch: abort" "$RESULTS_DIR/tangle-validation-evidence-abort.md" && \
    grep -q "threshold: 70%" "$RESULTS_DIR/tangle-validation-evidence-abort.md" && \
    grep -q "Failed: 1/1 result files" "$RESULTS_DIR/tangle-validation-evidence-abort.md"
); then
    test_pass
else
    test_fail "abort path did not leave a useful validation report"
fi


test_case "state manifest diff reports changed path instead of ENTRY token"
before_manifest="$RESULTS_DIR/state-before-manifest.txt"
after_manifest="$RESULTS_DIR/state-after-manifest.txt"
printf '%s\n' '## manifest' $'ENTRY\tsrc/app/state.ts\t100644 old\tfile:old' > "$before_manifest"
printf '%s\n' '## manifest' $'ENTRY\tsrc/app/state.ts\t100644 old\tfile:new' > "$after_manifest"
manifest_delta=$(tangle_state_manifest_paths_changed "$before_manifest" "$after_manifest")
if [[ "$manifest_delta" == "src/app/state.ts" ]] && [[ "$manifest_delta" != *"ENTRY"* ]]; then
    test_pass
else
    test_fail "manifest delta returned wrong path token: [$manifest_delta]"
fi

test_case "worktree evidence fails closed when temp file allocation fails"
if TMPDIR=/dev/null check_tangle_worktree_changes "$RESULTS_DIR/before-empty.txt" "" >/dev/null 2>&1; then
    test_fail "worktree evidence failed open after mktemp failure"
else
    test_pass
fi

test_case "validate_tangle_results forwards parent-owned state snapshot"
validate_source=$(declare -f validate_tangle_results)
if grep -Fq 'check_tangle_worktree_changes "$worktree_before_file" "$baseline_head" "$worktree_before_state_file"' <<< "$validate_source"; then
    test_pass
else
    test_fail "validate_tangle_results dropped the worktree state snapshot argument"
fi

test_summary
;;

tangle-outcome-reporting)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT/scripts/lib/testing.sh"
test_suite "tangle terminal outcome reporting"
mkdir -p "$TEST_TMP_DIR"

RED=""
GREEN=""
YELLOW=""
NC=""
_BOX_TOP=""
_BOX_BOT=""
MAX_QUALITY_RETRIES=0
QUALITY_THRESHOLD=75
LOOP_UNTIL_APPROVED=false
CI_MODE=true
OCTOPUS_ANTISYCOPHANCY=false
OCTOPUS_FILE_VALIDATION=false

log() { :; }
record_task_metric() { :; }
write_structured_decision() { :; }
retry_failed_subtasks() { :; }
evaluate_quality_branch() { printf '%s\n' "proceed"; }
get_gate_threshold() { printf '%s\n' "75"; }

make_result() {
    local name="$1" status="$2" output="${3:-work completed}"
    local path="$TEST_TMP_DIR/$name.md"
    cat > "$path" <<EOF
# Agent: test
# Task ID: $name
## Output
$output
## Status: $status
EOF
    printf '%s\n' "$path"
}

success=$(make_result success 'SUCCESS')
stalled=$(make_result stalled 'STALLED - PARTIAL RESULTS (exit code: 76)')
timeout=$(make_result timeout 'TIMEOUT - PARTIAL RESULTS (exit code: 124)')
persistence=$(make_result persistence 'FAILED (Execution contract persistence failed)')
failed=$(make_result failed 'FAILED (provider error)')
blocked=$(make_result blocked 'SUCCESS' 'Cannot complete: sandbox is blocking filesystem access.')

for spec in \
    "$success:success" \
    "$stalled:stalled" \
    "$timeout:timeout" \
    "$persistence:persistence_failed" \
    "$failed:failed" \
    "$blocked:blocked"; do
    file="${spec%:*}"
    expected="${spec##*:}"
    test_case "classifies $(basename "$file") as $expected"
    if [[ "$(tangle_result_terminal_outcome "$file")" == "$expected" ]]; then
        test_pass
    else
        test_fail "unexpected terminal outcome"
    fi
done

test_case "summarizes mixed terminal outcomes"
summary=$(tangle_result_paths_outcome_summary "$success
$stalled
$timeout
$persistence
$failed
$blocked")
if [[ "$summary" == "1 succeeded, 1 stalled, 1 timed out, 1 persistence failed, 1 blocked, 1 failed" ]]; then
    test_pass
else
    test_fail "unexpected summary: $summary"
fi

test_case "accepts result: retry candidate prefixes"
summary=$(tangle_result_paths_outcome_summary "result:$timeout
result:$persistence")
if [[ "$summary" == "1 timed out, 1 persistence failed" ]]; then
    test_pass
else
    test_fail "unexpected retry summary: $summary"
fi

test_case "counts missing dispatched results as unknown"
summary=$(tangle_result_paths_outcome_summary "$success" $'success\nmissing')
if [[ "$summary" == "1 succeeded, 1 unknown" ]]; then
    test_pass
else
    test_fail "missing dispatched result was not reported as unknown: $summary"
fi

test_case "reachable validation report includes missing dispatched result"
validation_results="$TEST_TMP_DIR/reachable-validation"
mkdir -p "$validation_results"
cp "$success" "$validation_results/test-tangle-outcomes-0.md"
RESULTS_DIR="$validation_results"
WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
mkdir -p "$WORKSPACE_DIR"
if validate_tangle_results "outcomes" "Report terminal outcomes" "" "" "" $'success\nmissing' >/dev/null 2>&1 &&
   grep -q -- '- Terminal Outcomes: 1 succeeded, 1 unknown' "$RESULTS_DIR/tangle-validation-outcomes.md"; then
    test_pass
else
    test_fail "reachable validation path did not report the missing dispatched result"
fi

environment_blocked_output='## Worktree Changes

Implemented source and tests in five authorized files.

## Verification

Incomplete due to an environment blocker:

- `pnpm install --frozen-lockfile --offline`: failed with `EPERM`.
- Focused Vitest runs: blocked because `vitest` is unavailable.'
setup_blocked_output='## Verification

Blocked by environment setup:

- Build/lint/typecheck/test could not start: `turbo` not found.

The implementation is therefore incomplete pending dependency installation, regeneration, and the prescribed gates.'
pending_gates_output='## Verification

- **Blocked:** `pnpm platform:check` needs dependencies that are not installed.'
complete_output='## Worktree Changes

- Blocked users are excluded from search results.
- Incomplete payloads are rejected with a 400 response.

## Integration Evidence

- Blocked-user filtering is wired into the search route.

## Verification

- Blockers: none.
- `pnpm test`: 12 passed.'
emphasized_incomplete_output='## Verification

The implementation is **incomplete** pending dependency installation.'
negated_output='## Verification

Implementation complete. No task is blocked. All tests passed.
No subtask remains incomplete.

- Blocked: none
- **Incomplete:** no
- Blocked: no
- Blocked: N/A'
cleared_then_blocked_output='## Verification

- Blocked: none

Gates: the verification is still blocked until `turbo` is installed.'
explained_blocker_output='## Verification

- Blocked: no network access; dependency installation and tests could not run.'
cleared_and_blocked_line_output='## Verification

Blocked: none. The implementation is incomplete pending dependency installation.'

for spec in \
    "environment-blocked:$environment_blocked_output:blocked" \
    "setup-blocked:$setup_blocked_output:blocked" \
    "pending-gates:$pending_gates_output:blocked" \
    "emphasized-incomplete:$emphasized_incomplete_output:blocked" \
    "cleared-then-blocked:$cleared_then_blocked_output:blocked" \
    "explained-blocker:$explained_blocker_output:blocked" \
    "cleared-and-blocked-line:$cleared_and_blocked_line_output:blocked" \
    "complete-with-blocked-terms:$complete_output:success" \
    "negated-blockers:$negated_output:success"; do
    name="${spec%%:*}"
    expected="${spec##*:}"
    output="${spec#*:}"
    output="${output%:*}"
    file=$(make_result "$name" 'SUCCESS' "$output")
    test_case "classifies a successful launch whose output reports $name as $expected"
    if [[ "$(tangle_result_terminal_outcome "$file")" == "$expected" ]]; then
        test_pass
    else
        test_fail "unexpected terminal outcome: $(tangle_result_terminal_outcome "$file")"
    fi
done

test_case "a subtask that reports itself incomplete fails the quality gate"
self_report_results="$TEST_TMP_DIR/self-report-validation"
mkdir -p "$self_report_results"
make_result self-report 'SUCCESS' "$setup_blocked_output" > /dev/null
cp "$TEST_TMP_DIR/self-report.md" "$self_report_results/test-tangle-selfreport-0.md"
RESULTS_DIR="$self_report_results"
WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
mkdir -p "$WORKSPACE_DIR"
validate_tangle_results "selfreport" "Implement the plan" "" "" "" "self-report" >/dev/null 2>&1 || true
self_report_validation="$RESULTS_DIR/tangle-validation-selfreport.md"
if grep -q -- '### Quality Gate: FAILED' "$self_report_validation" &&
   grep -q -- '- Success Rate: 0% ' "$self_report_validation" &&
   grep -q -- '- Terminal Outcomes: 1 blocked' "$self_report_validation"; then
    test_pass
else
    test_fail "gate scored a self-reported incomplete subtask as: $(grep -E 'Quality Gate|Success Rate|Terminal Outcomes' "$self_report_validation" 2>/dev/null | tr '\n' ' ')"
fi

test_case "watcher reports finished rather than complete"
if grep -q 'subtasks finished' "$PROJECT_ROOT/scripts/lib/workflows.sh" \
   && ! grep -q 'subtasks complete' "$PROJECT_ROOT/scripts/lib/workflows.sh"; then
    test_pass
else
    test_fail "watcher still labels terminal tasks as complete"
fi

test_case "retry branch reports candidate terminal outcomes"
if grep -q 'Retrying failed subtasks:' "$PROJECT_ROOT/scripts/lib/testing.sh" \
   && grep -q 'candidate terminal outcomes:' "$PROJECT_ROOT/scripts/lib/testing.sh"; then
    test_pass
else
    test_fail "retry branch is missing terminal outcome reporting"
fi

test_summary
;;

tangle-verification-only)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "tangle verification-only"
source "$PROJECT_ROOT/scripts/lib/workflows.sh"

TEST_ROOT="$TEST_TMP_DIR/tangle-verification-only"
SOURCE_REPO="$TEST_ROOT/source"
WORKSPACE_DIR="$TEST_ROOT/state"
RESULTS_DIR="$TEST_ROOT/results"
OCTOPUS_VERIFY_WORKTREE_ROOT="$TEST_ROOT/worktrees"
mkdir -p "$SOURCE_REPO" "$WORKSPACE_DIR" "$RESULTS_DIR"
trap 'rm -rf "$TEST_ROOT"' EXIT INT TERM

git -C "$SOURCE_REPO" init -q
git -C "$SOURCE_REPO" config user.email octopus-tests@example.invalid
git -C "$SOURCE_REPO" config user.name "Octopus Tests"
printf 'baseline\n' > "$SOURCE_REPO/baseline.txt"
git -C "$SOURCE_REPO" add baseline.txt
git -C "$SOURCE_REPO" commit -qm baseline

PROJECT_ROOT="$SOURCE_REPO"
AGENT_RESULT='{"baselinePassed":true,"defectReproduced":false,"implementationRequired":false,"evidence":{"commands":["test"],"failingTests":[],"summary":"green"}}'
RUN_AGENT_CALLS_FILE="$TEST_ROOT/run-agent-calls"
: > "$RUN_AGENT_CALLS_FILE"
SPAWN_CALLS=0
log() { :; }
run_agent_sync() {
    printf 'call\n' >> "$RUN_AGENT_CALLS_FILE"
    printf 'temporary write\n' > verification-write.txt
    printf '%s\n' "$AGENT_RESULT"
}
spawn_agent_capture_pid() {
    SPAWN_CALLS=$((SPAWN_CALLS + 1))
    return 99
}

OCTOPUS_VERIFY_RUN_ID="verified-no-change"
status=0
tangle_verify "verify existing fix" || status=$?

test_case "green baseline returns VERIFIED_NO_CHANGE"
if [[ "$status" -eq 0 && "$TANGLE_VERIFICATION_STATUS" == "VERIFIED_NO_CHANGE" ]]; then
    test_pass
else
    test_fail "unexpected status=$status verification=$TANGLE_VERIFICATION_STATUS"
fi

test_case "verification writes are discarded"
if [[ ! -e "$SOURCE_REPO/verification-write.txt" && ! -e "$OCTOPUS_VERIFY_WORKTREE_ROOT/verified-no-change" ]]; then
    test_pass
else
    test_fail "verification worktree or writes leaked"
fi

test_case "verification artifact is structured"
if jq -e '.status == "VERIFIED_NO_CHANGE" and .baselinePassed == true' "$TANGLE_VERIFICATION_RESULT_FILE" >/dev/null; then
    test_pass
else
    test_fail "verification artifact is invalid"
fi

test_case "verification never launches implementers"
run_agent_calls=$(wc -l < "$RUN_AGENT_CALLS_FILE" | tr -d '[:space:]')
if [[ "$run_agent_calls" -eq 1 && "$SPAWN_CALLS" -eq 0 ]]; then
    test_pass
else
    test_fail "unexpected run/spawn calls: $run_agent_calls/$SPAWN_CALLS"
fi

AGENT_RESULT='{"baselinePassed":false,"defectReproduced":true,"implementationRequired":true,"evidence":{"commands":["test"],"failingTests":["example"],"summary":"reproduced"}}'
OCTOPUS_VERIFY_RUN_ID="defect-reproduced"
status=0
tangle_verify "reproduce defect" || status=$?

test_case "reproduced defect does not auto-implement"
if [[ "$status" -eq 2 && "$TANGLE_VERIFICATION_STATUS" == "DEFECT_REPRODUCED" && "$SPAWN_CALLS" -eq 0 ]]; then
    test_pass
else
    test_fail "reproduced defect status was not preserved"
fi


test_case "unsafe verification run IDs are rejected"
for unsafe_id in "../escape" "/absolute" "nested/path" "bad id" ".."; do
    OCTOPUS_VERIFY_RUN_ID="$unsafe_id"
    status=0
    tangle_verify "unsafe id" >/dev/null 2>&1 || status=$?
    if [[ "$status" -eq 0 ]]; then
        test_fail "unsafe run ID was accepted: $unsafe_id"
        break
    fi
done
if [[ "${status:-1}" -ne 0 ]]; then
    test_pass
fi

AGENT_RESULT='{"baselinePassed":true,"defectReproduced":false,"implementationRequired":true,"evidence":{"commands":["test"],"failingTests":[],"summary":"contradictory"}}'
OCTOPUS_VERIFY_RUN_ID="contradictory-result"
status=0
tangle_verify "reject contradictory result" || status=$?

test_case "contradictory verification fails closed"
if [[ "$status" -eq 1 \
    && "$TANGLE_VERIFICATION_STATUS" == "NEEDS_DIAGNOSIS" \
    && "$(jq -r '.error' "$TANGLE_VERIFICATION_RESULT_FILE")" == "invalid verification result" ]]; then
    test_pass
else
    test_fail "contradictory verification was accepted"
fi

AGENT_RESULT='{"baselinePassed":false,"defectReproduced":true,"implementationRequired":true,"evidence":{"commands":[7],"failingTests":[],"summary":"bad command evidence"}}'
OCTOPUS_VERIFY_RUN_ID="non-string-command-evidence"
status=0
tangle_verify "reject non-string command evidence" || status=$?

test_case "non-string command evidence fails closed"
if [[ "$status" -eq 1 \
    && "$TANGLE_VERIFICATION_STATUS" == "NEEDS_DIAGNOSIS" \
    && "$(jq -r '.error' "$TANGLE_VERIFICATION_RESULT_FILE")" == "invalid verification result" ]]; then
    test_pass
else
    test_fail "non-string command evidence was accepted"
fi

AGENT_RESULT='{"baselinePassed":false,"defectReproduced":true,"implementationRequired":true,"evidence":{"commands":["test"],"failingTests":[false],"summary":"bad failing-test evidence"}}'
OCTOPUS_VERIFY_RUN_ID="non-string-failing-test-evidence"
status=0
tangle_verify "reject non-string failing-test evidence" || status=$?

test_case "non-string failing-test evidence fails closed"
if [[ "$status" -eq 1 \
    && "$TANGLE_VERIFICATION_STATUS" == "NEEDS_DIAGNOSIS" \
    && "$(jq -r '.error' "$TANGLE_VERIFICATION_RESULT_FILE")" == "invalid verification result" ]]; then
    test_pass
else
    test_fail "non-string failing-test evidence was accepted"
fi

AGENT_RESULT='not-json'
OCTOPUS_VERIFY_RUN_ID="invalid-result"
status=0
tangle_verify "invalid result" || status=$?

test_case "malformed verification fails closed"
if [[ "$status" -eq 1 && "$TANGLE_VERIFICATION_STATUS" == "NEEDS_DIAGNOSIS" ]]; then
    test_pass
else
    test_fail "malformed verification did not fail closed"
fi

# ── caller traps must survive tangle_verify ──────────────────────────────────
# tangle_cleanup_verification_context used to run `trap - EXIT INT TERM`, which
# discarded orchestrate.sh's own EXIT trap (the one that removes
# $OCTOPUS_TMP_DIR) and leaked a temp directory on every verify run.
test_case "tangle_verify restores the caller's EXIT trap"
trap_probe="$TEST_ROOT/trap-probe"
rm -f "$trap_probe"
(
    trap 'printf caller-trap-ran > "'"$trap_probe"'"' EXIT
    AGENT_RESULT='not-json'
    OCTOPUS_VERIFY_RUN_ID="trap-restore"
    tangle_verify "trap restore probe" >/dev/null 2>&1 || true
) || true
if [[ -f "$trap_probe" && "$(cat "$trap_probe")" == "caller-trap-ran" ]]; then
    test_pass
else
    test_fail "caller EXIT trap was cleared by tangle_verify (temp dirs would leak)"
fi

test_summary
;;

tangle-verification-signals)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "tangle verification signals"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"

for signal in INT TERM; do
    test_case "verification cleanup invokes saved $signal trap and cannot resume"
    marker="$TEST_TMP_DIR/caller-${signal}.marker"
    exit_marker="$TEST_TMP_DIR/caller-${signal}-exit.marker"
    continued="$TEST_TMP_DIR/continued-${signal}.marker"
    child="$TEST_TMP_DIR/verify-${signal}.sh"
    cat > "$child" <<'CHILD'
#!/usr/bin/env bash
set -euo pipefail
WORKFLOWS="$1"
MARKER="$2"
EXIT_MARKER="$3"
CONTINUED="$4"
SIGNAL="$5"
# shellcheck source=/dev/null
source "$WORKFLOWS"
log() { :; }
trap 'printf "caller-exit\n" > "$EXIT_MARKER"' EXIT
trap 'printf "caller-signal\n" > "$MARKER"' "$SIGNAL"
TANGLE_VERIFY_PREV_EXIT_TRAP=$(trap -p EXIT)
TANGLE_VERIFY_PREV_INT_TRAP=$(trap -p INT)
TANGLE_VERIFY_PREV_TERM_TRAP=$(trap -p TERM)
trap "tangle_handle_verification_signal $SIGNAL" "$SIGNAL"
kill -s "$SIGNAL" "$$"
printf 'resumed\n' > "$CONTINUED"
CHILD
    chmod +x "$child"
    set +e
    bash "$child" "$WORKFLOWS" "$marker" "$exit_marker" "$continued" "$signal"
    rc=$?
    set -e
    expected=143
    [[ "$signal" == "INT" ]] && expected=130
    if [[ "$rc" -eq "$expected" ]] && [[ -f "$marker" ]] && [[ -f "$exit_marker" ]] && [[ ! -e "$continued" ]]; then
        test_pass
    else
        test_fail "$signal handler rc=$rc expected=$expected marker=$(test -f "$marker" && echo yes || echo no) exit_marker=$(test -f "$exit_marker" && echo yes || echo no) continued=$(test -e "$continued" && echo yes || echo no)"
    fi
done

test_case "saved signal trap receives the interrupted function arguments"
marker="$TEST_TMP_DIR/caller-argument.marker"
child="$TEST_TMP_DIR/verify-caller-argument.sh"
cat > "$child" <<'CHILD'
#!/usr/bin/env bash
set -euo pipefail
WORKFLOWS="$1"
MARKER="$2"
# shellcheck source=/dev/null
source "$WORKFLOWS"
log() { :; }
trap 'printf "%s\n" "$1" > "$MARKER"' INT
TANGLE_VERIFY_PREV_EXIT_TRAP=$(trap -p EXIT)
TANGLE_VERIFY_PREV_INT_TRAP=$(trap -p INT)
TANGLE_VERIFY_PREV_TERM_TRAP=$(trap -p TERM)
trap 'tangle_handle_verification_signal INT "$@"' INT
function_with_signal() {
    kill -INT "$$"
}
function_with_signal preserved-argument
CHILD
chmod +x "$child"
set +e
bash "$child" "$WORKFLOWS" "$marker"
rc=$?
set -e
if [[ "$rc" -eq 130 && "$(< "$marker")" == "preserved-argument" ]]; then
    test_pass
else
    test_fail "saved trap saw the handler signal instead of caller argument: rc=$rc value=$(cat "$marker" 2>/dev/null || echo missing)"
fi

for signal in INT TERM; do
    for trap_mode in return exit; do
        test_case "saved $signal trap cannot override signal status with $trap_mode"
        marker="$TEST_TMP_DIR/caller-${signal}-${trap_mode}.marker"
        continued="$TEST_TMP_DIR/continued-${signal}-${trap_mode}.marker"
        child="$TEST_TMP_DIR/verify-${signal}-${trap_mode}.sh"
        cat > "$child" <<'CHILD'
#!/usr/bin/env bash
set -euo pipefail
WORKFLOWS="$1"
MARKER="$2"
CONTINUED="$3"
SIGNAL="$4"
TRAP_MODE="$5"
# shellcheck source=/dev/null
source "$WORKFLOWS"
log() { :; }
if [[ "$TRAP_MODE" == "return" ]]; then
    trap 'printf "caller-signal\n" > "$MARKER"; return 0' "$SIGNAL"
else
    trap 'printf "caller-signal\n" > "$MARKER"; exit 1' "$SIGNAL"
fi
TANGLE_VERIFY_PREV_EXIT_TRAP=$(trap -p EXIT)
TANGLE_VERIFY_PREV_INT_TRAP=$(trap -p INT)
TANGLE_VERIFY_PREV_TERM_TRAP=$(trap -p TERM)
trap "tangle_handle_verification_signal $SIGNAL" "$SIGNAL"
kill -s "$SIGNAL" "$$"
printf 'resumed\n' > "$CONTINUED"
CHILD
        chmod +x "$child"
        set +e
        bash "$child" "$WORKFLOWS" "$marker" "$continued" "$signal" "$trap_mode"
        rc=$?
        set -e
        expected=143
        [[ "$signal" == "INT" ]] && expected=130
        if [[ "$rc" -eq "$expected" ]] && [[ -f "$marker" ]] && [[ ! -e "$continued" ]]; then
            test_pass
        else
            test_fail "$signal/$trap_mode handler rc=$rc expected=$expected marker=$(test -f "$marker" && echo yes || echo no) continued=$(test -e "$continued" && echo yes || echo no)"
        fi
    done
done

test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
