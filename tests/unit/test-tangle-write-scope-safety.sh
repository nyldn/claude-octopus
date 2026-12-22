#!/usr/bin/env bash
# Fixture variables are consumed by sourced runtime code.
# shellcheck disable=SC2034
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'tangle-write-scope-safety
        tangle-oversized-scope-violations
        tangle-post-execution-scope-contract
        tangle-scope-violation-scaling' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
tangle-write-scope-safety)
# Regression checks for /octo:develop parallel write-scope safety.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "tangle write-scope safety"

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
TEST_TMP_DIR="${TEST_TMP_DIR:-/tmp/octopus-tests-$$}"
RESULTS_DIR="$TEST_TMP_DIR/tangle-write-scope-safety"
LOGS_DIR="$RESULTS_DIR/logs"
WORKSPACE_DIR="$RESULTS_DIR/workspace"
rm -rf "$RESULTS_DIR"
mkdir -p "$WORKSPACE_DIR/.octo/agents"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM

DIRECT_PROMPT=""
DIRECT_TASK_ID=""
PARALLEL_SPAWNED=false
VALIDATION_CALLED=false
TANGLE_STATUS=0

log() { :; }
octopus_phase_banner() { :; }
display_workflow_cost_estimate() { return 0; }
reset_provider_lockouts() { :; }
get_role_agent() {
    case "$1" in
        code-reviewer) printf "%s\n" "codex-review" ;;
        implementer-heavy) printf "%s\n" "codex" ;;
        architect) printf "%s\n" "claude-opus" ;;
        *) printf "%s\n" "agy" ;;
    esac
}
_octopus_profile_route_json() { printf "%s\n" "null"; }
design_review_ceremony() { :; }
fleet_dispatch_begin() { :; }
fleet_dispatch_end() { :; }
run_agent_sync() {
    if [[ "${OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED:-}" == "tangle-decomposition-adequacy" ]]; then
        printf '%s\n' 'VERDICT: PASS' 'SCOPE_REVIEW: NONE' 'REASONS: fixture decomposition is adequate'
        return 0
    fi
    cat <<'EOF'
1. [CODING] Add the reference prefix. Files: src/lib/templates/NA02_REQUEST_REPORT.ts
2. [CODING] Add legal wording to the same template. Files: src/lib/templates/NA02_REQUEST_REPORT.ts, src/lib/legal/legalReferenceCatalog.ts
EOF
}
spawn_agent_capture_pid() {
    local task_id="$3"
    touch "$RESULTS_DIR/parallel.spawned"
    printf '%s\n' "$2" > "$RESULTS_DIR/${task_id}.prompt"
    mkdir -p "$WORKSPACE_DIR/.octo/agents"
    printf '0\n' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
    printf '%s\n' "$$"
}
spawn_agent() {
    DIRECT_PROMPT="$2"
    DIRECT_TASK_ID="$3"
}
validate_tangle_results() {
    VALIDATION_CALLED=true
}

test_case "directory write scopes overlap contained files"
if tangle_scopes_overlap "src/lib/templates/" "src/lib/templates/NA02_REQUEST_REPORT.ts" && \
   ! tangle_scopes_overlap "src/lib/templates/" "src/lib/legal/legalReferenceCatalog.ts"; then
    test_pass
else
    test_fail "directory/file overlap detection is incorrect"
fi

test_case "write scope extraction reads only Files clause"
scopes=$(tangle_extract_write_scopes "[CODING] Update docs after reading src/context.ts. Files: README.md, docs/setup.md")
if [[ "$scopes" == *"README.md"* ]] && \
   [[ "$scopes" == *"docs/setup.md"* ]] && \
   [[ "$scopes" != *"src/context.ts"* ]]; then
    test_pass
else
    test_fail "write scope extraction did not isolate Files clause; got: $scopes"
fi

test_case "write scope extraction requires explicit Files clause"
scopes=$(tangle_extract_write_scopes "[CODING] Update src/context.ts after reading README.md")
if [[ -z "$scopes" ]]; then
    test_pass
else
    test_fail "write scope extraction parsed arbitrary prose without Files clause: $scopes"
fi

test_case "write scope extraction accepts root-level filenames"
scopes=$(tangle_extract_write_scopes "[CODING] Update build files. Files: Makefile, Dockerfile, package.json")
if [[ "$scopes" == *"Makefile"* ]] && \
   [[ "$scopes" == *"Dockerfile"* ]] && \
   [[ "$scopes" == *"package.json"* ]]; then
    test_pass
else
    test_fail "write scope extraction rejected root-level filenames; got: $scopes"
fi

test_case "write scope extraction accepts balanced Markdown wrappers"
scopes=$(tangle_extract_write_scopes '[CODING] Update docs. Files: `README.md`, "docs/setup.md"')
if [[ "$scopes" == *"README.md"* ]] && [[ "$scopes" == *"docs/setup.md"* ]]; then
    test_pass
else
    test_fail "balanced scope wrappers were not removed safely; got: $scopes"
fi

test_case "known scope lookup falls back to pwd when PROJECT_ROOT is invalid"
real_project_root="$PROJECT_ROOT"
if (
    cd "$real_project_root"
    PROJECT_ROOT="$TEST_TMP_DIR/missing-project-root"
    tangle_scope_is_known_or_explicit_new_file "scripts/lib/workflows.sh"
); then
    test_pass
else
    test_fail "known scope lookup did not fall back when PROJECT_ROOT was invalid"
fi

test_case "repo context resolution falls back to pwd when PROJECT_ROOT is invalid"
resolved_scopes=$(
    cd "$real_project_root"
    PROJECT_ROOT="$TEST_TMP_DIR/missing-project-root" \
        tangle_resolve_repo_context_files "Update workflow safety. Files: scripts/lib/workflows.sh"
)
if [[ "$resolved_scopes" == *"scripts/lib/workflows.sh"* ]]; then
    test_pass
else
    test_fail "repo context resolution did not fall back when PROJECT_ROOT was invalid: $resolved_scopes"
fi

test_case "existing non-git PROJECT_ROOT does not resolve scopes from unrelated pwd repo"
resolved_scopes=$(
    cd "$real_project_root"
    mkdir -p "$TEST_TMP_DIR/not-a-repo"
    PROJECT_ROOT="$TEST_TMP_DIR/not-a-repo" \
        tangle_resolve_repo_context_files "Update workflow safety. Files: scripts/lib/workflows.sh"
)
if [[ -z "$resolved_scopes" ]]; then
    test_pass
else
    test_fail "repo context resolution used cwd repo despite explicit non-git PROJECT_ROOT: $resolved_scopes"
fi

test_case "known scope lookup honors existing non-git PROJECT_ROOT files"
if (
    cd "$real_project_root"
    mkdir -p "$TEST_TMP_DIR/not-a-repo/scripts/lib"
    touch "$TEST_TMP_DIR/not-a-repo/scripts/lib/workflows.sh"
    PROJECT_ROOT="$TEST_TMP_DIR/not-a-repo"
    tangle_scope_is_known_or_explicit_new_file "scripts/lib/workflows.sh"
); then
    test_pass
else
    test_fail "known scope lookup ignored files under explicit non-git PROJECT_ROOT"
fi

original_prompt="Update src/lib/templates/NA02_REQUEST_REPORT.ts and src/lib/legal/legalReferenceCatalog.ts without producing duplicate subject prefixes."

tangle_develop "$original_prompt" >/dev/null && TANGLE_STATUS=0 || TANGLE_STATUS=$?

test_case "repairable overlapping coding scopes are consolidated and dispatched"
if [[ "$TANGLE_STATUS" -eq 0 ]] && [[ -f "$RESULTS_DIR/parallel.spawned" ]]; then
    test_pass
else
    test_fail "repairable overlap did not consolidate into a runnable decomposition"
fi

test_case "overlapping coding tasks are consolidated before worker dispatch"
spawned_prompt_files=$(find "$RESULTS_DIR" -maxdepth 1 -type f -name 'tangle-*.prompt' | sort)
spawned_prompt_count=$(printf '%s\n' "$spawned_prompt_files" | sed '/^$/d' | wc -l | tr -d '[:space:]')
spawned_prompt=""
if [[ "$spawned_prompt_count" -eq 1 ]]; then
    spawned_prompt=$(cat "$spawned_prompt_files")
fi
if [[ "$spawned_prompt_count" -eq 1 ]] && \
   [[ "$spawned_prompt" == *"Add the reference prefix"* ]] && \
   [[ "$spawned_prompt" == *"Add legal wording to the same template"* ]] && \
   [[ "$spawned_prompt" == *"src/lib/templates/NA02_REQUEST_REPORT.ts"* ]] && \
   [[ "$spawned_prompt" == *"src/lib/legal/legalReferenceCatalog.ts"* ]]; then
    test_pass
else
    test_fail "worker dispatch did not receive exactly one consolidated coding prompt"
fi

# Repo-context is resolution/read guidance, not implicit extra write authority.
test_case "Task-only paths cannot become effective write scope"
task_only_subtask="[CODING] Demo — Files: missing/declared.ts — Task: inspect scripts/lib/workflows.sh only"
task_only_effective=$(tangle_effective_write_scopes "$task_only_subtask")
if [[ "$task_only_effective" == "missing/declared.ts" ]] && \
   [[ "$task_only_effective" != *"scripts/lib/workflows.sh"* ]]; then
    test_pass
else
    test_fail "Task prose path leaked into effective write scope: $task_only_effective"
fi

test_case "write scope resolution does not expand domain-keyword heuristics"
heuristic_subtask="[CODING] Demo — Files: missing/commands/execute.js — Task: update only the declared file"
heuristic_effective=$(tangle_effective_write_scopes "$heuristic_subtask")
if [[ "$heuristic_effective" == "missing/commands/execute.js" ]] && \
   [[ "$heuristic_effective" != *"README.md"* ]] && \
   [[ "$heuristic_effective" != *"package.json"* ]]; then
    test_pass
else
    test_fail "heuristic repo context leaked into write scope: $heuristic_effective"
fi

test_case "unsafe declared scopes are dropped before fallback"
unsafe_subtask="[CODING] Demo — Files: .git/hooks/pre-commit — Task: update hook"
unsafe_effective=$(tangle_effective_write_scopes "$unsafe_subtask")
if [[ -z "$unsafe_effective" ]]; then
    test_pass
else
    test_fail "unsafe declared scope survived effective-scope filtering: $unsafe_effective"
fi

test_case "decomposition validation rejects mixed safe and unsafe scopes"
unsafe_decomposition="1. [CODING] Demo — Files: scripts/lib/workflows.sh, .git/hooks/pre-commit — Task: update workflow"
if unsafe_reason=$(tangle_validate_parallel_write_scopes "$unsafe_decomposition"); then
    test_fail "decomposition validation accepted an unsafe declared scope"
elif [[ "$unsafe_reason" == *"unsafe write scope '.git/hooks/pre-commit'"* ]]; then
    test_pass
else
    test_fail "unexpected unsafe-scope rejection reason: $unsafe_reason"
fi

test_case "decomposition validation rejects an absolute scope filtered by normalization"
absolute_decomposition="1. [CODING] Demo — Files: scripts/lib/workflows.sh, /tmp/outside — Task: update workflow"
if absolute_reason=$(tangle_validate_parallel_write_scopes "$absolute_decomposition"); then
    test_fail "decomposition validation accepted an absolute declared scope"
elif [[ "$absolute_reason" == *"unsafe write scope '/tmp/outside'"* ]]; then
    test_pass
else
    test_fail "unexpected absolute-scope rejection reason: $absolute_reason"
fi

test_case "decomposition validation rejects a wildcard scope filtered by normalization"
wildcard_decomposition="1. [CODING] Demo — Files: scripts/lib/workflows.sh, scripts/* — Task: update workflow"
if wildcard_reason=$(tangle_validate_parallel_write_scopes "$wildcard_decomposition"); then
    test_fail "decomposition validation accepted a wildcard declared scope"
elif [[ "$wildcard_reason" == *"unsafe write scope 'scripts/*'"* ]]; then
    test_pass
else
    test_fail "unexpected wildcard-scope rejection reason: $wildcard_reason"
fi

test_case "scope punctuation is validated instead of stripped"
punctuation_bypass=false
for malformed_scope in 'scripts/[ab].sh' 'scripts/{a,b}.sh' 'scripts/(ab).sh' 'scripts/foo"bar.sh'; do
    if tangle_validate_parallel_write_scopes \
        "1. [CODING] Demo — Files: ${malformed_scope} — Task: update workflow" >/dev/null 2>&1; then
        punctuation_bypass=true
        break
    fi
done
if [[ "$punctuation_bypass" == "false" ]]; then
    test_pass
else
    test_fail "malformed scope punctuation was erased before validation: $malformed_scope"
fi

test_case "Files clause requires an exact pre-Task boundary"
boundary_bypass=false
for malformed_line in \
    '1. [CODING] Demo — NoFiles: scripts/lib/workflows.sh — Task: update workflow' \
    '1. [CODING] Demo — No Files: scripts/lib/workflows.sh — Task: update workflow' \
    '1. [CODING] Demo — Profile Files: scripts/lib/workflows.sh — Task: update workflow' \
    '1. [CODING] Demo — Task: discuss Files: scripts/lib/workflows.sh'; do
    if tangle_validate_parallel_write_scopes "$malformed_line" >/dev/null 2>&1; then
        boundary_bypass=true
        break
    fi
done
if [[ "$boundary_bypass" == "false" ]]; then
    test_pass
else
    test_fail "non-clause Files text granted write scope: $malformed_line"
fi

test_case "scope extraction is locale-stable for em-dash separators"
locale_scopes=$(LC_ALL=C tangle_extract_write_scopes \
    '1. [CODING] Demo — Files: scripts/lib/workflows.sh — Task: update workflow')
if [[ "$locale_scopes" == "scripts/lib/workflows.sh" ]]; then
    test_pass
else
    test_fail "LC_ALL=C produced stray scope tokens: $locale_scopes"
fi

test_case "dotted directories and case aliases cannot bypass overlap checks"
if tangle_scopes_overlap '.github' '.github/workflows/test.yml' && \
   tangle_scopes_overlap '.future-config' '.future-config/settings.yml' && \
   tangle_scopes_overlap 'README.md' 'readme.md'; then
    test_pass
else
    test_fail "filesystem aliases were treated as disjoint"
fi

test_case "write scopes cannot traverse repository symlinks"
symlink_repo="$TEST_TMP_DIR/symlink-repo"
symlink_outside="$TEST_TMP_DIR/symlink-outside"
mkdir -p "$symlink_repo/scripts" "$symlink_outside"
git -C "$symlink_repo" init -q
touch "$symlink_repo/scripts/tracked.sh"
git -C "$symlink_repo" add scripts/tracked.sh
ln -s "$symlink_outside" "$symlink_repo/escape"
ln -s "$symlink_repo/.git/hooks" "$symlink_repo/hooks-alias"
symlink_escape_rc=0
symlink_git_rc=0
(
    PROJECT_ROOT="$symlink_repo"
    tangle_validate_parallel_write_scopes \
        '1. [CODING] Demo — Files: escape/newfile — Task: write outside'
) >/dev/null 2>&1 || symlink_escape_rc=$?
(
    PROJECT_ROOT="$symlink_repo"
    tangle_validate_parallel_write_scopes \
        '1. [CODING] Demo — Files: hooks-alias/pre-commit — Task: write a hook'
) >/dev/null 2>&1 || symlink_git_rc=$?
if [[ "$symlink_escape_rc" -ne 0 && "$symlink_git_rc" -ne 0 ]]; then
    test_pass
else
    test_fail "symlink scope escaped validation: outside=$symlink_escape_rc git=$symlink_git_rc"
fi

test_case "ambiguous invented basenames fail closed"
ambiguous_repo="$TEST_TMP_DIR/ambiguous-repo"
mkdir -p "$ambiguous_repo/one" "$ambiguous_repo/two"
git -C "$ambiguous_repo" init -q
touch "$ambiguous_repo/one/SKILL.md" "$ambiguous_repo/two/SKILL.md"
git -C "$ambiguous_repo" add one/SKILL.md two/SKILL.md
ambiguous_rc=0
(
    PROJECT_ROOT="$ambiguous_repo"
    tangle_validate_parallel_write_scopes \
        '1. [CODING] Demo — Files: missing/SKILL.md — Task: update a skill'
) >/dev/null 2>&1 || ambiguous_rc=$?
if [[ "$ambiguous_rc" -ne 0 ]]; then
    test_pass
else
    test_fail "ambiguous scope remained as phantom write authority"
fi

test_case "scope normalization cannot erase or narrow unsafe declarations"
normalization_bypass_failed=false
for unsafe_scope in 'scripts/..' '.' '..' './' '././' '..:123'; do
    normalization_bypass_reason=""
    normalization_bypass_rc=0
    normalization_bypass_reason=$(tangle_validate_parallel_write_scopes \
        "1. [CODING] Demo — Files: scripts/lib/workflows.sh, ${unsafe_scope} — Task: update workflow") || normalization_bypass_rc=$?
    if [[ "$normalization_bypass_rc" -eq 0 || "$normalization_bypass_reason" != *"unsafe write scope"* ]]; then
        normalization_bypass_failed=true
        break
    fi
done
if [[ "$normalization_bypass_failed" == "false" ]]; then
    test_pass
else
    test_fail "unsafe scope was erased or narrowed before validation: ${unsafe_scope} => ${normalization_bypass_rc}:${normalization_bypass_reason}"
fi

test_case "decomposition validation rejects duplicate Files clauses regardless of order"
duplicate_files_unsafe_first="1. [CODING] Demo — Files: /tmp/outside — Task: first Files: scripts/lib/workflows.sh — Task: second"
duplicate_files_unsafe_last="1. [CODING] Demo — Files: scripts/lib/workflows.sh — Task: first Files: /tmp/outside — Task: second"
duplicate_first_reason=""
duplicate_last_reason=""
duplicate_first_rc=0
duplicate_last_rc=0
duplicate_first_reason=$(tangle_validate_parallel_write_scopes "$duplicate_files_unsafe_first") || duplicate_first_rc=$?
duplicate_last_reason=$(tangle_validate_parallel_write_scopes "$duplicate_files_unsafe_last") || duplicate_last_rc=$?
if [[ "$duplicate_first_rc" -ne 0 && "$duplicate_last_rc" -ne 0 ]] &&
   [[ "$duplicate_first_reason" == *"exactly one Files clause"* ]] &&
   [[ "$duplicate_last_reason" == *"exactly one Files clause"* ]]; then
    test_pass
else
    test_fail "duplicate Files clauses were not rejected consistently: first=[$duplicate_first_rc:$duplicate_first_reason] last=[$duplicate_last_rc:$duplicate_last_reason]"
fi

test_case "later malformed declarations take precedence over earlier repairable overlaps"
overlap_before_malformed=$'1. [CODING] First — Files: scripts/lib/workflows.sh — Task: first\n2. [CODING] Second — Files: scripts/lib/workflows.sh — Task: second\n3. [CODING] Malformed — Files: tests/unit/test-tangle-write-scope-safety.sh Files: /tmp/outside — Task: third'
overlap_before_malformed_reason=""
overlap_before_malformed_reason=$(tangle_validate_parallel_write_scopes "$overlap_before_malformed") || true
if [[ "$overlap_before_malformed_reason" == *"coding subtask 3 must contain exactly one Files clause"* ]]; then
    test_pass
else
    test_fail "earlier overlap hid a later malformed declaration: $overlap_before_malformed_reason"
fi

test_case "path aliases cannot bypass overlap detection"
slash_alias_decomposition=$'1. [CODING] First — Files: scripts//lib/workflows.sh — Task: first\n2. [CODING] Second — Files: scripts/lib/workflows.sh — Task: second'
dot_alias_decomposition=$'1. [CODING] First — Files: ././scripts/lib/workflows.sh — Task: first\n2. [CODING] Second — Files: scripts/lib/workflows.sh — Task: second'
slash_alias_rc=0
dot_alias_rc=0
tangle_validate_parallel_write_scopes "$slash_alias_decomposition" >/dev/null || slash_alias_rc=$?
tangle_validate_parallel_write_scopes "$dot_alias_decomposition" >/dev/null || dot_alias_rc=$?
if [[ "$slash_alias_rc" -ne 0 && "$dot_alias_rc" -ne 0 ]]; then
    test_pass
else
    test_fail "equivalent path spellings were treated as disjoint: slash=$slash_alias_rc dot=$dot_alias_rc"
fi

punctuation_alias_rc=0
tangle_validate_parallel_write_scopes $'1. [CODING] First — Files: scripts/lib/workflows.sh. — Task: update workflow\n2. [CODING] Second — Files: scripts/lib/workflows.sh — Task: update workflow tests' >/dev/null 2>&1 || punctuation_alias_rc=$?

test_case "trailing sentence punctuation cannot disguise an overlapping scope"
if [[ "$punctuation_alias_rc" -ne 0 ]]; then
    test_pass
else
    test_fail "trailing punctuation made equivalent scopes appear disjoint"
fi

test_case "write scope resolution permits a unique basename match"
basename_subtask="[CODING] Demo — Files: missing/workflows.sh — Task: update the declared workflow file"
basename_effective=$(tangle_effective_write_scopes "$basename_subtask")
if [[ "$basename_effective" == "scripts/lib/workflows.sh" ]]; then
    test_pass
else
    test_fail "unique basename was not resolved strictly: $basename_effective"
fi

test_case "repo context does not grant write scope beyond Files clause"
scope_prompt=$(build_tangle_subtask_prompt \
    "Update the request report safely." \
    "Update report — Files: src/lib/templates/NA02_REQUEST_REPORT.ts — Task: inspect src/lib/legal/legalReferenceCatalog.ts but do not edit it")
if [[ "$scope_prompt" == *"Files: paths/directories as the exclusive write-scope authority"* ]] && \
   [[ "$scope_prompt" == *"does not grant permission to edit additional files"* ]]; then
    test_pass
else
    test_fail "subtask prompt still treats repository context as implicit write authorization"
fi


test_case "adaptive mode treats Files as initial ownership and requires expansion evidence"
OCTOPUS_TANGLE_WRITE_SCOPE_MODE=adaptive
adaptive_scope_prompt=$(build_tangle_subtask_prompt \
    "Update the request report safely." \
    "Update report — Files: src/lib/templates/NA02_REQUEST_REPORT.ts — Task: also wire any required safe repository call site")
unset OCTOPUS_TANGLE_WRITE_SCOPE_MODE
if [[ "$adaptive_scope_prompt" == *"initial ownership and coordination scope, not an exclusive write jail"* ]] && \
   [[ "$adaptive_scope_prompt" == *"## Scope Expansions"* ]] && \
   [[ "$adaptive_scope_prompt" == *"You may expand to safe repository paths necessary for the original task"* ]]; then
    test_pass
else
    test_fail "adaptive prompt did not expose controlled write-scope expansion semantics"
fi

test_case "repairable overlap does not spawn direct fallback"
if [[ -z "$DIRECT_TASK_ID" && -z "$DIRECT_PROMPT" ]]; then
    test_pass
else
    test_fail "direct fallback was spawned despite deterministic overlap repair"
fi

test_case "repaired decomposition reaches tangle validation"
if [[ "$VALIDATION_CALLED" == "true" ]]; then
    test_pass
else
    test_fail "validation did not run after deterministic overlap repair"
fi

run_agent_sync() {
    if [[ "${OCTOPUS_UNBOUNDED_EXECUTION_SUPERVISED:-}" == "tangle-decomposition-adequacy" ]]; then
        printf '%s\n' 'VERDICT: PASS' 'SCOPE_REVIEW: NONE' 'REASONS: fixture decomposition is adequate'
        return 0
    fi
    cat <<'EOF'
1. [CODING] First overlap — Files: scripts/lib/workflows.sh — Task: update workflow
2. [CODING] Second overlap — Files: scripts/lib/workflows.sh — Task: update tests
3. [CODING] Later unsafe declaration — Files: tests/unit/test-tangle-write-scope-safety.sh Files: /tmp/outside — Task: update safety tests
EOF
}
rm -f "$RESULTS_DIR/parallel.spawned"
DIRECT_PROMPT=""
DIRECT_TASK_ID=""
unsafe_tangle_rc=0
tangle_develop "$original_prompt" >/dev/null 2>&1 || unsafe_tangle_rc=$?

test_case "later unsafe declarations cannot be laundered through earlier overlap consolidation"
if [[ "$unsafe_tangle_rc" -ne 0 && ! -f "$RESULTS_DIR/parallel.spawned" ]] &&
   [[ -z "$DIRECT_TASK_ID" && -z "$DIRECT_PROMPT" ]]; then
    test_pass
else
    test_fail "unsafe overlapping decomposition reached worker dispatch"
fi

test_summary
;;

tangle-oversized-scope-violations)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT_SRC="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "tangle oversized scope-violation list"

mkdir -p "$TEST_TMP_DIR"
LONG_ENTRIES_FILE="$TEST_TMP_DIR/long-entries.txt"
LONG_ENTRY_COUNT=40
awk -v count="$LONG_ENTRY_COUNT" 'BEGIN {
    filler = "0"
    while (length(filler) < 60000) filler = filler filler
    filler = substr(filler, 1, 60000)
    for (i = 0; i < count; i++) printf ".pnpm-store/v10/files/%02x/%s-index.json\n", i, filler
}' > "$LONG_ENTRIES_FILE"
FIRST_LONG_ENTRY=$(sed -n 1p "$LONG_ENTRIES_FILE")
LAST_LONG_ENTRY=$(sed -n "${LONG_ENTRY_COUNT}p" "$LONG_ENTRIES_FILE")

STORE_PATHS_FILE="$TEST_TMP_DIR/store-paths.txt"
STORE_PATH_COUNT=31884
awk -v count="$STORE_PATH_COUNT" 'BEGIN {
    for (i = 0; i < count; i++) printf ".pnpm-store/v10/files/%02x/%060d-index.json\n", i % 256, i
}' > "$STORE_PATHS_FILE"
FIRST_STORE_PATH=$(sed -n 1p "$STORE_PATHS_FILE")
TWENTIETH_STORE_PATH=$(sed -n 20p "$STORE_PATHS_FILE")
TWENTY_FIRST_STORE_PATH=$(sed -n 21p "$STORE_PATHS_FILE")

test_case "an oversized out-of-scope list fails the write-scope pre-gate and later commands still run"
if (
    source "$PROJECT_ROOT_SRC/scripts/lib/testing.sh"
    source "$PROJECT_ROOT_SRC/scripts/lib/workflows.sh"
    log() { :; }
    validate_tangle_results() { touch "$TEST_TMP_DIR/base-validation-called"; }
    tangle_changed_paths_outside_write_scopes() { cat "$LONG_ENTRIES_FILE"; }
    RESULTS_DIR="$TEST_TMP_DIR/oversized-results"
    [[ "$(wc -c < "$LONG_ENTRIES_FILE")" -gt 2097152 ]] || exit 1
    rc=0
    tangle_validate_results_with_scope_contract oversized 'Edit app' "$TEST_TMP_DIR/before.txt" \
        '1. [CODING] Edit app — Files: src/app.ts — Task: edit the declared file.' || rc=$?
    [[ "$rc" -ne 0 && ! -e "$TEST_TMP_DIR/base-validation-called" ]] || exit 1
    [[ "$TANGLE_SCOPE_CONTRACT_VIOLATIONS" == "$(cat "$LONG_ENTRIES_FILE")" ]] || exit 1
    [[ "$(declare -p TANGLE_SCOPE_CONTRACT_VIOLATIONS)" != "declare -x"* ]] || exit 1
    /bin/date >/dev/null || exit 1
    mktemp "$TEST_TMP_DIR/after-validation.XXXXXX" >/dev/null || exit 1
    report="$RESULTS_DIR/tangle-validation-oversized.md"
    [[ "$TANGLE_VALIDATION_FILE" == "$report" ]] || exit 1
    grep -Fxq '**Status:** FAILED' "$report" &&
        grep -Fxq '**Reason:** deterministic write-scope pre-gate' "$report" &&
        grep -Fxq '#### FAILED: Out-of-Scope Worktree Changes' "$report" &&
        grep -Fxq -- "- $FIRST_LONG_ENTRY" "$report" &&
        grep -Fxq -- "- $LAST_LONG_ENTRY" "$report" &&
        [[ "$(grep -c '^- \.pnpm-store/' "$report")" -eq "$LONG_ENTRY_COUNT" ]]
); then
    test_pass
else
    test_fail "an oversized violation list broke later commands or lost the failed write-scope report"
fi

test_case "an oversized list becomes one scope-contract finding with a bounded detail"
if (
    source "$PROJECT_ROOT_SRC/scripts/lib/testing.sh"
    source "$PROJECT_ROOT_SRC/scripts/lib/workflows.sh"
    findings="$TEST_TMP_DIR/oversized-findings.json"
    printf '%s\n' '{"findings":[]}' > "$findings"
    tangle_ensure_scope_contract_finding "$findings" "$(cat "$STORE_PATHS_FILE")" || exit 1
    jq -e --arg first "$FIRST_STORE_PATH" --arg twentieth "$TWENTIETH_STORE_PATH" \
        --arg excluded "$TWENTY_FIRST_STORE_PATH" --arg remainder " ... and $((STORE_PATH_COUNT - 20)) more" '
        [.findings[] | select(.category == "scope-contract")] as $scope
        | ($scope | length) == 1
          and $scope[0].file == $first
          and ($scope[0].detail | contains($first + " "))
          and ($scope[0].detail | contains($twentieth + $remainder))
          and ($scope[0].detail | contains($excluded) | not)
          and ($scope[0].detail | endswith($remainder))
          and ($scope[0].detail | length) < 4096' "$findings" >/dev/null
); then
    test_pass
else
    test_fail "the scope-contract finding was not written or carried an unbounded detail"
fi

test_case "a short list keeps every entry in the finding detail"
if (
    source "$PROJECT_ROOT_SRC/scripts/lib/testing.sh"
    source "$PROJECT_ROOT_SRC/scripts/lib/workflows.sh"
    findings="$TEST_TMP_DIR/short-findings.json"
    printf '%s\n' '{"findings":[]}' > "$findings"
    tangle_ensure_scope_contract_finding "$findings" $'src/outside.ts\nThe parent-owned scope manifest changed before final validation.' || exit 1
    jq -e '.findings[0].detail == "Implementation changed paths outside the authorized Files:/Creates: write scopes; Reads: is context only: src/outside.ts The parent-owned scope manifest changed before final validation."' "$findings" >/dev/null
); then
    test_pass
else
    test_fail "a short violation list was truncated or reformatted"
fi

test_case "a failed progress snapshot is reported apart from missing worktree progress"
if (
    source "$PROJECT_ROOT_SRC/scripts/lib/testing.sh"
    source "$PROJECT_ROOT_SRC/scripts/lib/workflows.sh"
    state="$TEST_TMP_DIR/before-state.txt"
    printf '%s\n' unchanged > "$state"
    snapshot_tangle_worktree_state() { printf '%s\n' unchanged; }
    rc=0
    tangle_should_attempt_contextual_review 1 "$state" || rc=$?
    [[ "$rc" -eq 1 ]] || exit 1
    mktemp() { return 1; }
    rc=0
    tangle_should_attempt_contextual_review 1 "$state" || rc=$?
    [[ "$rc" -eq 2 ]]
); then
    test_pass
else
    test_fail "a helper failure was indistinguishable from an unchanged worktree"
fi

test_summary
;;

tangle-post-execution-scope-contract)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT_SRC="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$PROJECT_ROOT_SRC/scripts/lib/testing.sh"
source "$PROJECT_ROOT_SRC/scripts/lib/workflows.sh"

test_suite "tangle post-execution write scope contract"

TMP_ROOT="$TEST_TMP_DIR"
TMP_REPO="$TMP_ROOT/repo"
TMP_RESULTS="$TMP_ROOT/results"
mkdir -p "$TMP_REPO/src" "$TMP_RESULTS"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES \
    GIT_COMMON_DIR GIT_NAMESPACE GIT_PREFIX GIT_CONFIG GIT_CONFIG_PARAMETERS GIT_CONFIG_COUNT GIT_CONFIG_SYSTEM
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git -C "$TMP_REPO" init -q
git -C "$TMP_REPO" config user.email test@example.com
git -C "$TMP_REPO" config user.name Test
printf '%s\n' 'export const baseline = true;' > "$TMP_REPO/src/existing.ts"
printf '%s\n' '{"name":"fixture"}' > "$TMP_REPO/package.json"
git -C "$TMP_REPO" add src/existing.ts package.json
git -C "$TMP_REPO" -c commit.gpgsign=false commit -qm baseline

PROJECT_ROOT="$TMP_REPO"
RESULTS_DIR="$TMP_RESULTS"
export PROJECT_ROOT RESULTS_DIR
BEFORE="$RESULTS_DIR/before.txt"
snapshot_tangle_worktree_paths > "$BEFORE" || true

SUBTASKS='1. [CODING] Build UI — Reads: src/existing.ts — Files: package.json — Creates: web/ — Task: build the new UI without modifying the read-only source module.'

mkdir -p "$TMP_REPO/web/js"
printf '%s\n' 'console.log("ok")' > "$TMP_REPO/web/js/app.js"
printf '%s\n' '{"name":"fixture","scripts":{"build":"true"}}' > "$TMP_REPO/package.json"
printf '%s\n' 'export const baseline = false;' > "$TMP_REPO/src/existing.ts"

test_case "Reads paths are excluded from authorized write scopes"
write_scopes=$(tangle_authorized_write_scopes "$SUBTASKS")
read_scopes=$(tangle_authorized_read_scopes "$SUBTASKS")
if [[ "$write_scopes" == *"package.json"* ]] && [[ "$write_scopes" == *"web"* ]] && [[ "$write_scopes" != *"src/existing.ts"* ]] && [[ "$read_scopes" == "src/existing.ts" ]]; then
    test_pass
else
    test_fail "unexpected scope extraction: writes=[$write_scopes] reads=[$read_scopes]"
fi

test_case "Task prose labels do not override declared scope clauses"
SUBTASKS_WITH_LABEL_PROSE='1. [CODING] Build UI — Files: package.json — Creates: web/ — Reads: src/existing.ts — Task: explain why Files: src/decoy.ts, Creates: tmp/decoy/, and Reads: secrets.txt are not scope declarations.'
actual_files=$(tangle_raw_scope_clause "$SUBTASKS_WITH_LABEL_PROSE" "Files")
actual_creates=$(tangle_raw_scope_clause "$SUBTASKS_WITH_LABEL_PROSE" "Creates")
actual_reads=$(tangle_raw_scope_clause "$SUBTASKS_WITH_LABEL_PROSE" "Reads")
if [[ "$actual_files" == "package.json" ]] && \
   [[ "$actual_creates" == "web/" ]] && \
   [[ "$actual_reads" == "src/existing.ts" ]]; then
    test_pass
else
    test_fail "Task prose overrode declared scope: Files=[$actual_files] Creates=[$actual_creates] Reads=[$actual_reads]"
fi

test_case "Task-only scope labels do not grant write authorization"
TASK_ONLY_LABEL='1. [CODING] Explain scope — Reads: src/existing.ts — Task: document why Files: src/decoy.ts must remain untouched.'
if [[ -z "$(tangle_raw_scope_clause "$TASK_ONLY_LABEL" "Files")" ]]; then
    test_pass
else
    test_fail "Task prose was parsed as a Files declaration"
fi

test_case "post-execution scope check flags writes to Reads paths"
violations=$(tangle_changed_paths_outside_write_scopes "$SUBTASKS" "$BEFORE")
if [[ "$violations" == "src/existing.ts" ]]; then
    test_pass
else
    test_fail "expected only src/existing.ts violation; got: $violations"
fi

test_case "nested Creates and exact Files paths remain authorized"
if [[ "$violations" != *"web/js/app.js"* ]] && [[ "$violations" != *"package.json"* ]]; then
    test_pass
else
    test_fail "authorized paths were incorrectly reported: $violations"
fi

# Isolate the wrapper from the existing quality gate; this suite specifically
# verifies the deterministic scope contract and whether the base gate is invoked.
VALIDATE_CALLS=0
validate_tangle_results() {
    local task_group="$1"
    VALIDATE_CALLS=$((VALIDATE_CALLS + 1))
    printf '%s\n' '# baseline validation' > "$RESULTS_DIR/tangle-validation-${task_group}.md"
    return 0
}
log() { :; }

test_case "validation wrapper fails and records out-of-scope changed paths"
status=0
tangle_validate_results_with_scope_contract fixture 'Build UI' "$BEFORE" "$SUBTASKS" || status=$?
report="$RESULTS_DIR/tangle-validation-fixture.md"
if [[ "$status" -ne 0 ]] && [[ "$VALIDATE_CALLS" -eq 0 ]] && grep -q 'deterministic write-scope pre-gate' "$report" && grep -q 'FAILED: Out-of-Scope Worktree Changes' "$report" && grep -q -- '- src/existing.ts' "$report" && grep -q 'Reads: never grants write permission' "$report"; then
    test_pass
else
    test_fail "scope violation did not fail before base validation/retries; calls=$VALIDATE_CALLS"
fi

test_case "adaptive mode records out-of-scope changes as evidence and still runs base validation"
VALIDATE_CALLS=0
export OCTOPUS_TANGLE_WRITE_SCOPE_MODE=adaptive
adaptive_status=0
tangle_validate_results_with_scope_contract adaptive 'Build UI' "$BEFORE" "$SUBTASKS" || adaptive_status=$?
unset OCTOPUS_TANGLE_WRITE_SCOPE_MODE
adaptive_report="$RESULTS_DIR/tangle-validation-adaptive.md"
if [[ "$adaptive_status" -eq 0 ]] && [[ "$VALIDATE_CALLS" -eq 1 ]] && grep -q 'Adaptive Write Scope Expansions' "$adaptive_report" && grep -q -- '- src/existing.ts' "$adaptive_report" && [[ -z "${TANGLE_SCOPE_CONTRACT_VIOLATIONS:-}" ]]; then
    test_pass
else
    test_fail "adaptive scope expansion remained fatal or lost evidence; status=$adaptive_status calls=$VALIDATE_CALLS"
fi
VALIDATE_CALLS=0

test_case "adaptive mode rejects undeclared credential changes before quality review"
printf '%s\n' 'fixture-only' > "$TMP_REPO/.env"
printf '%s\n' '{}' > "$TMP_REPO/auth.json"
export OCTOPUS_TANGLE_WRITE_SCOPE_MODE=adaptive
credential_status=0
tangle_validate_results_with_scope_contract adaptive-credentials 'Build UI' "$BEFORE" "$SUBTASKS" || credential_status=$?
unset OCTOPUS_TANGLE_WRITE_SCOPE_MODE
credential_report="$RESULTS_DIR/tangle-validation-adaptive-credentials.md"
if [[ "$credential_status" -ne 0 ]] && [[ "$VALIDATE_CALLS" -eq 0 ]] && \
   grep -q 'Unsafe adaptive scope path: .env.' "$credential_report" && \
   grep -q 'Unsafe adaptive scope path: auth.json.' "$credential_report"; then
    test_pass
else
    test_fail "adaptive credential changes reached ordinary quality validation"
fi
rm -f "$TMP_REPO/.env" "$TMP_REPO/auth.json"
VALIDATE_CALLS=0

test_case "adaptive mode keeps protected and symlink paths fatal"
mkdir -p "$TMP_REPO/.octo" "$TMP_REPO/outside"
ln -s "$TMP_REPO/outside" "$TMP_REPO/escape"
if tangle_adaptive_scope_path_is_safe "src/existing.ts" && \
   ! tangle_adaptive_scope_path_is_safe ".octo/forged.txt" && \
   ! tangle_adaptive_scope_path_is_safe ".OCTO/forged.txt" && \
   ! tangle_adaptive_scope_path_is_safe ".CLAUDE-OCTOPUS/runtime.txt" && \
   ! tangle_adaptive_scope_path_is_safe "escape/forged.txt"; then
    test_pass
else
    test_fail "adaptive scope safety accepted a protected or symlink path"
fi

test_case "adaptive validation separates safe evidence from unsafe fatal paths"
saved_changed_paths_function="$(declare -f tangle_changed_paths_outside_write_scopes)"
tangle_changed_paths_outside_write_scopes() {
    printf '%s\n' 'src/existing.ts' 'escape/forged.txt' '.octo/forged.txt'
}
VALIDATE_CALLS=0
export OCTOPUS_TANGLE_WRITE_SCOPE_MODE=adaptive
mixed_status=0
tangle_validate_results_with_scope_contract adaptive-mixed 'Build UI' "$BEFORE" "$SUBTASKS" || mixed_status=$?
unset OCTOPUS_TANGLE_WRITE_SCOPE_MODE
mixed_report="$RESULTS_DIR/tangle-validation-adaptive-mixed.md"
if [[ "$mixed_status" -ne 0 ]] && [[ "$VALIDATE_CALLS" -eq 0 ]] && \
   grep -q -- '- src/existing.ts' "$mixed_report" && \
   grep -q 'Unsafe adaptive scope path: escape/forged.txt.' "$mixed_report" && \
   grep -q 'Unsafe adaptive scope path: .octo/forged.txt.' "$mixed_report"; then
    test_pass
else
    test_fail "adaptive validation did not separate safe evidence from unsafe fatal paths"
fi
eval "$saved_changed_paths_function"
rm -f "$TMP_REPO/escape"

test_case "adaptive validation preserves multiple integrity failures"
saved_changed_paths_function="$(declare -f tangle_changed_paths_outside_write_scopes)"
tangle_changed_paths_outside_write_scopes() {
    return 1
}
VALIDATE_CALLS=0
export TANGLE_WORKTREE_BEFORE_STATE_DIGEST=stale-state-digest
integrity_state_snapshot="$TMP_RESULTS/before-state-integrity.txt"
snapshot_tangle_worktree_state > "$integrity_state_snapshot"
integrity_status=0
tangle_validate_results_with_scope_contract adaptive-integrity 'Build UI' "$BEFORE" "$SUBTASKS" "" "" "$integrity_state_snapshot" || integrity_status=$?
unset TANGLE_WORKTREE_BEFORE_STATE_DIGEST
integrity_report="$RESULTS_DIR/tangle-validation-adaptive-integrity.md"
if [[ "$integrity_status" -ne 0 ]] && [[ "$VALIDATE_CALLS" -eq 0 ]] && \
   grep -q 'The parent-owned worktree state snapshot changed' "$integrity_report" && \
   grep -q 'Unable to verify final worktree changes against immutable start HEAD' "$integrity_report"; then
    test_pass
else
    test_fail "adaptive validation overwrote an earlier integrity failure; status=$integrity_status calls=$VALIDATE_CALLS"
fi
eval "$saved_changed_paths_function"

test_case "adaptive mode keeps a changed parent-owned state snapshot fatal"
state_snapshot="$TMP_RESULTS/before-state.txt"
snapshot_tangle_worktree_state > "$state_snapshot"
export TANGLE_WORKTREE_BEFORE_STATE_DIGEST=stale-state-digest
state_status=0
tangle_validate_results_with_scope_contract adaptive-state 'Build UI' "$BEFORE" "$SUBTASKS" "" "$(tangle_scope_manifest_digest "$SUBTASKS")" "$state_snapshot" || state_status=$?
unset TANGLE_WORKTREE_BEFORE_STATE_DIGEST
state_report="$RESULTS_DIR/tangle-validation-adaptive-state.md"
if [[ "$state_status" -ne 0 ]] && [[ "$VALIDATE_CALLS" -eq 0 ]] && grep -q 'The parent-owned worktree state snapshot changed' "$state_report" && ! grep -q 'PASS: every changed path' "$state_report"; then
    test_pass
else
    test_fail "adaptive mode cleared a parent-owned state integrity failure; status=$state_status calls=$VALIDATE_CALLS"
fi

test_case "adaptive mode keeps a changed scope manifest fatal"
manifest_status=0
tangle_validate_results_with_scope_contract adaptive-manifest 'Build UI' "$BEFORE" "$SUBTASKS" "" stale-scope-manifest "$state_snapshot" || manifest_status=$?
manifest_report="$RESULTS_DIR/tangle-validation-adaptive-manifest.md"
if [[ "$manifest_status" -ne 0 ]] && [[ "$VALIDATE_CALLS" -eq 0 ]] && grep -q 'The parent-owned scope manifest changed' "$manifest_report" && ! grep -q 'PASS: every changed path' "$manifest_report"; then
    test_pass
else
    test_fail "adaptive mode cleared a scope manifest integrity failure; status=$manifest_status calls=$VALIDATE_CALLS"
fi
unset TANGLE_WORKTREE_BEFORE_STATE_DIGEST

test_case "scope violation is surfaced as one deterministic blocking finding"
findings="$TMP_ROOT/findings.json"
printf '%s\n' '{"findings":[]}' > "$findings"
tangle_ensure_scope_contract_finding "$findings" "$violations"
tangle_ensure_scope_contract_finding "$findings" "$violations"
count=$(jq '[.findings[] | select(.category == "scope-contract" and .severity == "normal" and .verdict == "confirmed")] | length' "$findings")
file=$(jq -r '.findings[] | select(.category == "scope-contract") | .file' "$findings")
if [[ "$count" -eq 1 ]] && [[ "$file" == "src/existing.ts" ]]; then
    test_pass
else
    test_fail "expected one deterministic scope-contract finding; count=$count file=$file"
fi

test_case "validation wrapper passes after illegal write is reverted"
git -C "$TMP_REPO" checkout -- src/existing.ts
status=0
tangle_validate_results_with_scope_contract repaired 'Build UI' "$BEFORE" "$SUBTASKS" || status=$?
report="$RESULTS_DIR/tangle-validation-repaired.md"
if [[ "$status" -eq 0 ]] && [[ "$VALIDATE_CALLS" -eq 1 ]] && grep -q '# baseline validation' "$report" && grep -q 'PASS: every changed path' "$report" && [[ -z "${TANGLE_SCOPE_CONTRACT_VIOLATIONS:-}" ]]; then
    test_pass
else
    test_fail "scope contract did not clear or base validation was not restored; calls=$VALIDATE_CALLS"
fi


test_case "multiple scope violations are separated by real newlines"
violations=$'src/existing.ts\nThe parent-owned scope manifest changed before final validation.'
report="$RESULTS_DIR/newline-report.md"
: > "$report"
tangle_append_write_scope_contract_report "$report" "package.json" "src/existing.ts" "$violations" ""
if grep -Fxq -- '- src/existing.ts' "$report" && \
   grep -Fxq -- '- The parent-owned scope manifest changed before final validation.' "$report" && \
   ! grep -Fq '\n' "$report"; then
    test_pass
else
    test_fail "scope violations were not rendered as distinct lines"
fi

test_case "write authorization keeps exact case and cannot widen to an ancestor"
saved_changed_paths_function="$(declare -f check_tangle_worktree_changes)"
check_tangle_worktree_changes() {
    printf '%s\n' src/Existing.ts src package.json/child web/js/app.js Web/other.js
}
exact_violations=$(tangle_changed_paths_outside_write_scopes \
    '1. [CODING] Edit source — Files: src/existing.ts, package.json — Creates: web/ — Task: edit declared files.' "$BEFORE")
eval "$saved_changed_paths_function"
# Compare exact paths independently of the host's collation order.
exact_violations=$(printf '%s\n' "$exact_violations" | LC_ALL=C sort)
if [[ "$exact_violations" == $'Web/other.js\npackage.json/child\nsrc\nsrc/Existing.ts' ]]; then
    test_pass
else
    test_fail "scope collision comparison widened exact authority: $exact_violations"
fi

test_case "workers cannot turn authorized files into directory write authority"
printf 'fixture\n' > "$TMP_REPO/CONFIG"
replacement_before="$RESULTS_DIR/replacement-before.txt"
replacement_state="$RESULTS_DIR/replacement-before-state.txt"
snapshot_tangle_worktree_paths > "$replacement_before"
snapshot_tangle_worktree_state > "$replacement_state"
replacement_head=$(git -C "$TMP_REPO" rev-parse HEAD)
replacement_subtasks='1. [CODING] Edit config — Files: package.json, CONFIG — Task: edit only the two declared files.'
cp "$TMP_REPO/package.json" "$RESULTS_DIR/package-before.json"
rm "$TMP_REPO/package.json" "$TMP_REPO/CONFIG"
mkdir "$TMP_REPO/package.json" "$TMP_REPO/CONFIG"
printf 'unauthorized\n' > "$TMP_REPO/package.json/child"
printf 'unauthorized\n' > "$TMP_REPO/CONFIG/child"
replacement_violations=$(tangle_changed_paths_outside_write_scopes "$replacement_subtasks" \
    "$replacement_before" "$replacement_head" "$replacement_state")
VALIDATE_CALLS=0
replacement_rc=0
tangle_validate_results_with_scope_contract replacement 'Edit config' \
    "$replacement_before" "$replacement_subtasks" "$replacement_head" \
    "$(tangle_scope_manifest_digest "$replacement_subtasks")" "$replacement_state" || replacement_rc=$?
if [[ "$replacement_violations" == $'CONFIG/child\npackage.json/child' \
        && "$replacement_rc" -ne 0 && "$VALIDATE_CALLS" -eq 0 ]]; then
    test_pass
else
    test_fail "worker filesystem edits widened authority: $replacement_violations status=$replacement_rc calls=$VALIDATE_CALLS"
fi
rm "$TMP_REPO/package.json/child" "$TMP_REPO/CONFIG/child"
rmdir "$TMP_REPO/package.json" "$TMP_REPO/CONFIG"
cp "$RESULTS_DIR/package-before.json" "$TMP_REPO/package.json"

test_summary
;;

tangle-scope-violation-scaling)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT_SRC="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "tangle write-scope pre-gate scaling"

mkdir -p "$TEST_TMP_DIR"
PATHS_FILE="$TEST_TMP_DIR/store-paths.txt"
PATH_COUNT=10000
TIME_LIMIT_SECONDS=30
awk -v count="$PATH_COUNT" 'BEGIN {
    for (i = 0; i < count; i++) printf ".pnpm-store/v10/files/%02x/%040d-index.json\n", i % 256, i
}' > "$PATHS_FILE"

test_case "the pre-gate collects ${PATH_COUNT} out-of-scope paths within ${TIME_LIMIT_SECONDS}s and reports every one in order"
if (
    source "$PROJECT_ROOT_SRC/scripts/lib/testing.sh"
    source "$PROJECT_ROOT_SRC/scripts/lib/workflows.sh"
    unset OCTOPUS_TANGLE_WRITE_SCOPE_MODE
    log() { :; }
    validate_tangle_results() { : > "$TEST_TMP_DIR/base-validation-called"; }
    tangle_changed_paths_outside_write_scopes() { cat "$PATHS_FILE"; }
    RESULTS_DIR="$TEST_TMP_DIR/results"
    expected=$(cat "$PATHS_FILE")
    rc=0
    start=$SECONDS
    tangle_validate_results_with_scope_contract scaling 'Edit app' "$TEST_TMP_DIR/before.txt" \
        '1. [CODING] Edit app — Files: src/app.ts — Task: edit the declared file.' 2>/dev/null || rc=$?
    elapsed=$((SECONDS - start))
    printf '%s\n' "$elapsed" > "$TEST_TMP_DIR/elapsed"
    report="$RESULTS_DIR/tangle-validation-scaling.md"
    [[ "$rc" -ne 0 && ! -e "$TEST_TMP_DIR/base-validation-called" ]] &&
        [[ "$elapsed" -lt "$TIME_LIMIT_SECONDS" ]] &&
        [[ "$TANGLE_SCOPE_CONTRACT_VIOLATIONS" == "$expected" ]] &&
        grep -Fxq '**Reason:** deterministic write-scope pre-gate' "$report" &&
        sed -n 's/^- \(\.pnpm-store\/.*\)$/\1/p' "$report" | cmp "$PATHS_FILE" -
); then
    test_pass
else
    test_fail "pre-gate took $(cat "$TEST_TMP_DIR/elapsed" 2>/dev/null || echo '?')s, lost paths, or failed to write its report"
fi

test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
