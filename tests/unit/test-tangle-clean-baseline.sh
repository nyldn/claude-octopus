#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'tangle-clean-baseline
        tangle-contextual-read-scope' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
tangle-clean-baseline)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "tangle clean Git baseline"
source "$PROJECT_ROOT/scripts/lib/workflows.sh"

TEST_ROOT="$TEST_TMP_DIR/tangle-clean-baseline"
REPO="$TEST_ROOT/repo"
mkdir -p "$REPO"

git -C "$REPO" init -q
git -C "$REPO" config user.email octopus-tests@example.invalid
git -C "$REPO" config user.name "Octopus Tests"
printf 'baseline\n' > "$REPO/tracked.txt"
printf 'ignored.log\n' > "$REPO/.gitignore"
git -C "$REPO" add tracked.txt .gitignore
git -C "$REPO" commit -qm baseline

PROJECT_ROOT="$REPO"
LOG_CAPTURE="$TEST_ROOT/log.txt"
log() { printf '%s %s\n' "$1" "$2" >> "$LOG_CAPTURE"; }

test_case "clean repository is accepted"
if tangle_require_clean_git_baseline; then
    test_pass
else
    test_fail "clean repository was rejected"
fi

test_case "tracked modifications are rejected"
printf 'changed\n' >> "$REPO/tracked.txt"
if tangle_require_clean_git_baseline >/dev/null 2>&1; then
    test_fail "tracked modification was accepted"
else
    test_pass
fi
git -C "$REPO" checkout -- tracked.txt

test_case "untracked files are rejected"
printf 'new\n' > "$REPO/untracked.txt"
if tangle_require_clean_git_baseline >/dev/null 2>&1; then
    test_fail "untracked file was accepted"
else
    test_pass
fi
rm -f "$REPO/untracked.txt"

test_case "one explicit untracked context file is accepted"
printf 'implementation brief\n' > "$REPO/SPEC.md"
if tangle_require_clean_git_baseline "$REPO/SPEC.md"; then
    test_pass
else
    test_fail "explicit untracked context file was rejected"
fi

test_case "an unrelated untracked file still blocks an allowed context file"
printf 'unrelated\n' > "$REPO/unrelated.txt"
if tangle_require_clean_git_baseline "$REPO/SPEC.md" >/dev/null 2>&1; then
    test_fail "unrelated dirty path was hidden by the context allowlist"
else
    test_pass
fi
rm -f "$REPO/SPEC.md" "$REPO/unrelated.txt"

test_case "a modified tracked context file is never allowlisted"
printf 'changed tracked input\n' >> "$REPO/tracked.txt"
if tangle_require_clean_git_baseline "$REPO/tracked.txt" >/dev/null 2>&1; then
    test_fail "modified tracked context bypassed the clean baseline"
else
    test_pass
fi
git -C "$REPO" checkout -- tracked.txt

test_case "an untracked context symlink is never allowlisted"
printf 'outside context\n' > "$TEST_ROOT/outside.md"
ln -s "$TEST_ROOT/outside.md" "$REPO/SPEC.md"
if tangle_require_clean_git_baseline "$REPO/SPEC.md" >/dev/null 2>&1; then
    test_fail "symlinked context bypassed the clean baseline"
else
    test_pass
fi
rm -f "$REPO/SPEC.md"


test_case "each blocking status entry is reported"
: > "$LOG_CAPTURE"
printf 'one\n' > "$REPO/untracked-one.txt"
printf 'two\n' > "$REPO/untracked-two.txt"
if tangle_require_clean_git_baseline >/dev/null 2>&1; then
    test_fail "dirty repository was accepted"
elif grep -Fq '?? untracked-one.txt' "$LOG_CAPTURE" \
    && grep -Fq '?? untracked-two.txt' "$LOG_CAPTURE"; then
    test_pass
else
    test_fail "not every blocking status entry was reported"
fi
rm -f "$REPO/untracked-one.txt" "$REPO/untracked-two.txt"

test_case "ignored files do not block the baseline"
printf 'ignored\n' > "$REPO/ignored.log"
if tangle_require_clean_git_baseline; then
    test_pass
else
    test_fail "ignored file blocked the baseline"
fi
rm -f "$REPO/ignored.log"

test_case "non-Git directories are rejected"
PROJECT_ROOT="$TEST_ROOT/not-git"
mkdir -p "$PROJECT_ROOT"
if tangle_require_clean_git_baseline >/dev/null 2>&1; then
    test_fail "non-Git directory was accepted"
else
    test_pass
fi

test_case "orchestrate enables the guard by default"
if grep -Fq 'OCTOPUS_TANGLE_REQUIRE_CLEAN_BASELINE="${OCTOPUS_TANGLE_REQUIRE_CLEAN_BASELINE:-true}"' "$PROJECT_ROOT/../../../../scripts/orchestrate.sh" 2>/dev/null; then
    test_pass
elif grep -Fq 'OCTOPUS_TANGLE_REQUIRE_CLEAN_BASELINE="${OCTOPUS_TANGLE_REQUIRE_CLEAN_BASELINE:-true}"' "$SCRIPT_DIR/../../scripts/orchestrate.sh"; then
    test_pass
else
    test_fail "orchestrate default guard configuration not found"
fi

test_summary
;;

tangle-contextual-read-scope)
# Regression checks for strict and contextual Tangle read-scope validation.

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "tangle contextual read scope"

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/workflows.sh"

tmp="$TEST_TMP_DIR/contextual-read-scope"
repo="$tmp/repo"; wiki="$tmp/project-docs"; outside="$tmp/other-project"
mkdir -p "$repo/src" "$wiki/plans" "$wiki/.runtime" "$outside" "$tmp/project-docs-evil"
git -C "$repo" init -q
printf "code\n" > "$repo/src/main.ts"
printf "plan\n" > "$wiki/plans/approved.md"
printf "other\n" > "$wiki/plans/other.md"
printf "other\n" > "$outside/other.md"
printf "secret\n" > "$wiki/.runtime/runtime.json"
printf "secret\n" > "$repo/.env"
printf "secret\n" > "$wiki/.env"
printf "auth\n" > "$wiki/auth.json"
printf "other\n" > "$tmp/project-docs-evil/other.md"
ln -s "$outside" "$wiki/escape"
ln -s "$wiki/.env" "$wiki/disguised.md"
ln -s "$outside" "$repo/src/escape"
ln -s "$wiki/plans/approved.md" "$repo/src/context.md"
ln -s "$repo/.env" "$repo/src/disguised.md"
git -C "$repo" add src/main.ts
export PROJECT_ROOT="$repo"
ok() {
    local name="$1"; shift
    test_case "$name"
    if "$@" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "expected command to succeed"
    fi
}
no() {
    local name="$1"; shift
    test_case "$name"
    if "$@" >/dev/null 2>&1; then
        test_fail "expected command to fail"
    else
        test_pass
    fi
}
has_guidance() { local text; text=$(build_tangle_subtask_prompt "Implement the plan" "$1"); [[ "$text" == *"Read context policy: contextual."* ]]; }
has_reasoning_scope() { local text; text=$(tangle_authorized_read_scopes "$1"); [[ $'\n'"$text"$'\n' == *$'\nsrc/reasoning.md\n'* ]]; }
unset OCTOPUS_TANGLE_READ_SCOPE_MODE OCTOPUS_TANGLE_CONTEXTUAL_READ_ROOTS
ok "strict is default" test "$(tangle_read_scope_mode)" = strict
ok "strict reads tracked code" tangle_read_scope_is_allowed src/main.ts
ok "strict permits future repo context" tangle_read_scope_is_allowed src/generated.ts
no "strict rejects absolute plan" tangle_read_scope_is_allowed "$wiki/plans/approved.md"
no "strict rejects relative secrets" tangle_read_scope_is_allowed .env
no "strict rejects symlink escape" tangle_read_scope_is_allowed src/escape/other.md
no "strict rejects disguised secret" tangle_read_scope_is_allowed src/disguised.md
export OCTOPUS_TANGLE_READ_SCOPE_MODE=contextual
export OCTOPUS_TANGLE_CONTEXTUAL_READ_ROOTS="$wiki"
ok "contextual reads approved external plan" tangle_read_scope_is_allowed "$wiki/plans/approved.md"
ok "contextual reads repo absolute path" tangle_read_scope_is_allowed "$repo/src/main.ts"
ok "contextual reads relative code" tangle_read_scope_is_allowed src/main.ts
ok "contextual preserves future repo reads" tangle_read_scope_is_allowed src/generated.ts
ok "authorized context symlink resolves safely" tangle_read_scope_is_allowed src/context.md
no "unrelated project remains forbidden" tangle_read_scope_is_allowed "$outside/other.md"
no "prefix sibling is not a child root" tangle_read_scope_is_allowed "$tmp/project-docs-evil/other.md"
no "external dot-env forbidden" tangle_read_scope_is_allowed "$wiki/.env"
no "relative dot-env forbidden" tangle_read_scope_is_allowed .env
no "external auth store forbidden" tangle_read_scope_is_allowed "$wiki/auth.json"
no "external disguised secret forbidden" tangle_read_scope_is_allowed "$wiki/disguised.md"
no "external symlink escape forbidden" tangle_read_scope_is_allowed "$wiki/escape/other.md"
no "external self-named hidden config forbidden" tangle_read_scope_is_allowed "$wiki/.runtime/runtime.json"
no "relative symlink escape forbidden" tangle_read_scope_is_allowed src/escape/other.md
no "relative disguised secret forbidden" tangle_read_scope_is_allowed src/disguised.md
no "relative traversal forbidden" tangle_read_scope_is_allowed ../project-docs/plans/approved.md
no "absolute traversal forbidden" tangle_read_scope_is_allowed "$wiki/plans/../plans/approved.md"
no "git metadata forbidden" tangle_read_scope_is_allowed .git/config
no "missing external context forbidden" tangle_read_scope_is_allowed "$wiki/plans/missing.md"
task="1. [CODING] Update — Reads: $wiki/plans/approved.md, src/ — Files: src/main.ts — Task: Implement the approved plan."
reasoning_task="1. [REASONING] Inspect — Reads: src/reasoning.md — Task: Analyze."
reasoning_prefix_task="1. [REASONING] Inspect — Reads: src/reasoning.md.bak — Task: Analyze."
ok "decomposition accepts external approved plan" tangle_validate_parallel_write_scopes "$task"
no "read entry cannot authorize external write" tangle_validate_parallel_write_scopes "1. [CODING] Bad — Reads: $wiki/plans/approved.md — Files: $wiki/plans/approved.md — Task: Edit context."
no "reasoning reads are validated too" tangle_validate_parallel_write_scopes "1. [REASONING] Inspect — Reads: $outside/other.md — Task: Analyze."
ok "scope report includes reasoning reads" has_reasoning_scope "$reasoning_task"
no "scope report does not confuse reasoning read prefixes" has_reasoning_scope "$reasoning_prefix_task"
no "duplicate Reads clauses rejected" tangle_validate_parallel_write_scopes "$task — Reads: $outside/other.md"
ok "worker prompt carries active policy" has_guidance "$task"
export OCTOPUS_TANGLE_CONTEXTUAL_READ_ROOTS="$wiki/plans/approved.md"
ok "single-file grant permits that file" tangle_read_scope_is_allowed "$wiki/plans/approved.md"
no "single-file grant does not grant siblings" tangle_read_scope_is_allowed "$wiki/plans/other.md"
export OCTOPUS_TANGLE_CONTEXTUAL_READ_ROOTS="/"
no "filesystem root is never a grant" tangle_read_scope_is_allowed "$outside/other.md"
unset OCTOPUS_TANGLE_CONTEXTUAL_READ_ROOTS
no "missing allowlist rejects external context" tangle_read_scope_is_allowed "$wiki/plans/approved.md"
export OCTOPUS_TANGLE_READ_SCOPE_MODE=strict
export OCTOPUS_TANGLE_CONTEXTUAL_READ_ROOTS="$wiki"
no "strict still rejects absolute contextual plan" tangle_validate_parallel_write_scopes "$task"
export OCTOPUS_TANGLE_READ_SCOPE_MODE=typo
no "invalid mode fails closed" tangle_read_scope_mode
no "invalid mode fails without Reads" tangle_validate_parallel_write_scopes "1. [CODING] Update — Files: src/main.ts — Task: Implement."

test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
