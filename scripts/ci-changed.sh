#!/usr/bin/env bash
# Select a proportional local gate from changed paths, failing closed to ci-local.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MANIFEST="$PROJECT_ROOT/tests/changed-scope.tsv"

LIST_ONLY=false
UNIT_ONLY=false
SKIP_SMOKE=false
SKIP_SYNC_CHECK=false
COMMITTED_ONLY=false
BASE_REF="${OCTOPUS_CHANGED_BASE:-}"
PLAN_OUT=""
EXECUTE_PLAN=""
PLAN_COMMIT_SHA=""
declare -a EXPLICIT_CHANGED=()
declare -a CHANGED_FILES=()
declare -a SELECTED_SUITES=()
declare -a MAPPING_LINES=()
declare -a FULL_REASONS=()
FULL_MATRIX=false

# Describe the selector interface without reading Git or running tests.
usage() {
    cat <<'EOF'
Usage: scripts/ci-changed.sh [--list] [--base REF] [--changed PATH ...]

Select and run a fail-closed local test gate from the changed files.
  --list                Print the deterministic plan without running it
  --base REF            Compare committed changes against REF
  --changed PATH        Test an explicit changed path instead of reading Git (repeatable)
  --unit-only           Fail closed to the complete unit suite (make test-unit-deep)
  --skip-smoke          Do not repeat the smoke gate (for CI jobs that run it separately)
  --skip-sync-check     Do not repeat sync-check (for CI jobs that run it separately)
  --committed-only      Ignore worktree-only changes (for clean-checkout CI callers)
  --write-plan PATH     Write a commit-SHA-bound JSON plan for reuse across CI jobs
  --execute-plan PATH   Execute a commit-SHA-bound JSON plan without recomputing git diff
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --list)
            LIST_ONLY=true
            shift
            ;;
        --base)
            [[ $# -ge 2 ]] || { echo "ERROR: --base requires a ref" >&2; exit 2; }
            BASE_REF="$2"
            shift 2
            ;;
        --changed)
            [[ $# -ge 2 ]] || { echo "ERROR: --changed requires a path" >&2; exit 2; }
            EXPLICIT_CHANGED+=("$2")
            shift 2
            ;;
        --unit-only)
            UNIT_ONLY=true
            shift
            ;;
        --skip-smoke)
            SKIP_SMOKE=true
            shift
            ;;
        --skip-sync-check)
            SKIP_SYNC_CHECK=true
            shift
            ;;
        --committed-only)
            COMMITTED_ONLY=true
            shift
            ;;
        --write-plan)
            [[ $# -ge 2 ]] || { echo "ERROR: --write-plan requires a path" >&2; exit 2; }
            PLAN_OUT="$2"
            shift 2
            ;;
        --execute-plan)
            [[ $# -ge 2 ]] || { echo "ERROR: --execute-plan requires a path" >&2; exit 2; }
            EXECUTE_PLAN="$2"
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: unknown argument: $1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

if [[ -n "$EXECUTE_PLAN" ]]; then
    if [[ -n "$PLAN_OUT" || ${#EXPLICIT_CHANGED[@]} -gt 0 || -n "$BASE_REF" || "$COMMITTED_ONLY" == "true" ]]; then
        echo "ERROR: --execute-plan cannot be combined with --write-plan, --changed, --base, or --committed-only" >&2
        exit 2
    fi
fi

if [[ -n "$PLAN_OUT" && "$PLAN_OUT" != /* ]]; then
    PLAN_OUT="$PWD/$PLAN_OUT"
fi
if [[ -n "$EXECUTE_PLAN" && "$EXECUTE_PLAN" != /* ]]; then
    EXECUTE_PLAN="$PWD/$EXECUTE_PLAN"
fi

cd "$PROJECT_ROOT"

# Check membership before unioning changed paths and selected suites.
array_contains() {
    local needle="$1"
    shift
    local item=""
    for item in "$@"; do
        [[ "$item" == "$needle" ]] && return 0
    done
    return 1
}

# Keep each changed path once so mapping order cannot duplicate work.
append_unique_changed() {
    local path="$1"
    [[ -n "$path" ]] || return 0
    if ! array_contains "$path" ${CHANGED_FILES[@]+"${CHANGED_FILES[@]}"}; then
        CHANGED_FILES+=("$path")
    fi
}

# Admit an existing mapped suite or require the full matrix.
append_selected_suite() {
    local suite="$1"
    local changed="$2"
    local pattern="$3"
    if [[ ! -f "$suite" ]]; then
        FULL_MATRIX=true
        FULL_REASONS+=("mapping '$pattern' for '$changed' names missing suite '$suite'")
        return 0
    fi
    if ! array_contains "$suite" ${SELECTED_SUITES[@]+"${SELECTED_SUITES[@]}"}; then
        SELECTED_SUITES+=("$suite")
    fi
}

if [[ -n "$EXECUTE_PLAN" ]]; then
    if [[ -L "$EXECUTE_PLAN" || ! -f "$EXECUTE_PLAN" ]]; then
        echo "ERROR: changed-scope plan must be an existing regular file: $EXECUTE_PLAN" >&2
        exit 2
    fi
    PLAN_COMMIT_SHA="$(git rev-parse --verify HEAD 2>/dev/null || true)"
    if [[ ! "$PLAN_COMMIT_SHA" =~ ^[0-9a-f]{40}$ ]]; then
        echo "ERROR: cannot resolve current HEAD commit SHA to verify changed-scope plan" >&2
        exit 2
    fi
    plan_parsed=""
    plan_parse_rc=0
    plan_parsed="$(python3 -I -S - "$EXECUTE_PLAN" "$PLAN_COMMIT_SHA" "$UNIT_ONLY" "$PROJECT_ROOT" <<'PY'
import json
import os
import re
import sys

plan_path, actual_sha, unit_only_flag, project_root = sys.argv[1:5]
want_unit_only = unit_only_flag == "true"

try:
    with open(plan_path, encoding="utf-8") as fh:
        plan = json.load(fh)
except Exception as exc:
    sys.stderr.write(f"ERROR: invalid changed-scope plan JSON: {exc}\n")
    sys.exit(2)

if not isinstance(plan, dict):
    sys.stderr.write("ERROR: changed-scope plan must be a JSON object\n")
    sys.exit(2)

if plan.get("schema_version") != 1:
    sys.stderr.write(f"ERROR: unsupported changed-scope plan schema_version: {plan.get('schema_version')!r}\n")
    sys.exit(2)

commit_sha = plan.get("commit_sha")
if not isinstance(commit_sha, str) or not re.fullmatch(r"[0-9a-f]{40}", commit_sha):
    sys.stderr.write("ERROR: changed-scope plan missing valid commit_sha\n")
    sys.exit(2)

if commit_sha != actual_sha:
    sys.stderr.write(
        f"ERROR: changed-scope plan commit_sha ({commit_sha}) does not match checkout HEAD ({actual_sha})\n"
    )
    sys.exit(2)

mode = plan.get("mode")
if mode not in ("focused", "full"):
    sys.stderr.write(f"ERROR: changed-scope plan has invalid mode: {mode!r}\n")
    sys.exit(2)

plan_unit_only = plan.get("unit_only")
if not isinstance(plan_unit_only, bool):
    sys.stderr.write("ERROR: changed-scope plan unit_only must be a boolean\n")
    sys.exit(2)

if want_unit_only and not plan_unit_only:
    sys.stderr.write("ERROR: changed-scope plan was not generated with --unit-only\n")
    sys.exit(2)

effective_unit_only = plan_unit_only

suites = plan.get("suites")
if not isinstance(suites, list) or not all(isinstance(s, str) and s for s in suites):
    sys.stderr.write("ERROR: changed-scope plan suites must be a list of non-empty strings\n")
    sys.exit(2)

if mode == "full":
    print(f"UNIT_ONLY\t{'true' if effective_unit_only else 'false'}")
    print("MODE\tfull")
    sys.exit(0)

if not suites:
    sys.stderr.write("ERROR: focused changed-scope plan contains no suites\n")
    sys.exit(2)

required_prefix = "tests/unit/" if effective_unit_only else "tests/"
scope_rel = "tests/unit" if effective_unit_only else "tests"
real_project_root = os.path.realpath(project_root)
real_scope_root = os.path.realpath(os.path.join(project_root, scope_rel))
seen_norm = set()

for suite in suites:
    if suite.startswith("/") or "\n" in suite or "\t" in suite or "\x00" in suite:
        sys.stderr.write(f"ERROR: unsafe suite path in changed-scope plan: {suite!r}\n")
        sys.exit(2)
    parts = suite.split("/")
    if any(part in ("", ".", "..") for part in parts):
        sys.stderr.write(f"ERROR: non-canonical suite path in changed-scope plan: {suite!r}\n")
        sys.exit(2)
    norm = os.path.normpath(suite)
    if norm != suite or norm in seen_norm:
        sys.stderr.write(f"ERROR: duplicate or non-canonical suite in changed-scope plan: {suite!r}\n")
        sys.exit(2)
    seen_norm.add(norm)
    if not suite.startswith(required_prefix):
        sys.stderr.write(f"ERROR: suite '{suite}' is outside allowed scope '{required_prefix}'\n")
        sys.exit(2)
    # Reject symlinks on every path component inside the repository root.
    cur = real_project_root
    for part in parts:
        cur = os.path.join(cur, part)
        if os.path.islink(cur):
            sys.stderr.write(f"ERROR: symlink component in changed-scope plan path: {suite}\n")
            sys.exit(2)
    full_path = os.path.join(real_project_root, suite)
    if not os.path.isfile(full_path):
        sys.stderr.write(f"ERROR: suite in changed-scope plan does not exist: {suite}\n")
        sys.exit(2)
    real_suite = os.path.realpath(full_path)
    if not real_suite.startswith(real_scope_root + os.sep):
        sys.stderr.write(f"ERROR: suite resolves outside allowed scope '{scope_rel}/': {suite}\n")
        sys.exit(2)

if "tests/unit/test-suite-reachability.sh" not in seen_norm:
    sys.stderr.write("ERROR: focused changed-scope plan missing required tests/unit/test-suite-reachability.sh\n")
    sys.exit(2)

print(f"UNIT_ONLY\t{'true' if effective_unit_only else 'false'}")
print("MODE\tfocused")
for suite in suites:
    print(f"SUITE\t{suite}")
PY
)" || plan_parse_rc=$?
    if [[ "$plan_parse_rc" -ne 0 ]]; then
        exit "$plan_parse_rc"
    fi
    while IFS=$'\t' read -r kind value; do
        case "$kind" in
            UNIT_ONLY)
                if [[ "$value" == "true" ]]; then
                    UNIT_ONLY=true
                fi
                ;;
            MODE)
                if [[ "$value" == "full" ]]; then
                    FULL_MATRIX=true
                    FULL_REASONS+=("changed-scope plan requires the full matrix")
                fi
                ;;
            SUITE)
                SELECTED_SUITES+=("$value")
                ;;
        esac
    done <<< "$plan_parsed"
elif [[ ${#EXPLICIT_CHANGED[@]} -gt 0 ]]; then
    for changed in "${EXPLICIT_CHANGED[@]}"; do
        append_unique_changed "$changed"
    done
else
    if [[ -z "$BASE_REF" ]]; then
        if git rev-parse --verify --quiet upstream/main >/dev/null; then
            BASE_REF="upstream/main"
        elif git rev-parse --verify --quiet origin/main >/dev/null; then
            BASE_REF="origin/main"
        fi
    fi

    committed_changed=""
    unstaged_changed=""
    staged_changed=""
    untracked_changed=""
    if [[ -z "$BASE_REF" ]] || ! git rev-parse --verify --quiet "$BASE_REF" >/dev/null; then
        FULL_MATRIX=true
        FULL_REASONS+=("no valid comparison base is available")
    elif ! git merge-base "$BASE_REF" HEAD >/dev/null 2>&1; then
        FULL_MATRIX=true
        FULL_REASONS+=("comparison base '$BASE_REF' has no merge base with HEAD")
    else
        if ! committed_changed="$(git diff --name-only "${BASE_REF}...HEAD" 2>/dev/null)"; then
            FULL_MATRIX=true
            FULL_REASONS+=("failed to diff committed changes from '$BASE_REF'")
        fi
    fi
    if [[ "$COMMITTED_ONLY" == "false" ]]; then
        if ! unstaged_changed="$(git diff --name-only 2>/dev/null)"; then
            FULL_MATRIX=true
            FULL_REASONS+=("failed to inspect unstaged changes")
        fi
        if ! staged_changed="$(git diff --cached --name-only 2>/dev/null)"; then
            FULL_MATRIX=true
            FULL_REASONS+=("failed to inspect staged changes")
        fi
        if ! untracked_changed="$(git ls-files --others --exclude-standard 2>/dev/null)"; then
            FULL_MATRIX=true
            FULL_REASONS+=("failed to inspect untracked changes")
        fi
    fi
    while IFS= read -r changed; do append_unique_changed "$changed"; done < <(
        printf '%s\n' "$committed_changed" "$unstaged_changed" "$staged_changed" "$untracked_changed" |
            sed '/^$/d' | LC_ALL=C sort -u
    )
fi

if [[ -z "$EXECUTE_PLAN" && ! -f "$MANIFEST" ]]; then
    FULL_MATRIX=true
    FULL_REASONS+=("changed-scope manifest is missing")
fi

if [[ ${#CHANGED_FILES[@]} -gt 1 ]]; then
    declare -a SORTED_CHANGED=()
    while IFS= read -r changed; do SORTED_CHANGED+=("$changed"); done < <(
        printf '%s\n' "${CHANGED_FILES[@]}" | LC_ALL=C sort -u
    )
    CHANGED_FILES=("${SORTED_CHANGED[@]}")
fi

if [[ -z "$EXECUTE_PLAN" && "$FULL_MATRIX" == "false" ]]; then
    for changed in ${CHANGED_FILES[@]+"${CHANGED_FILES[@]}"}; do
        matched=false
        while IFS=$'\t' read -r pattern suite_spec; do
            pattern="${pattern%$'\r'}"
            suite_spec="${suite_spec%$'\r'}"
            [[ -n "$pattern" && "$pattern" != \#* ]] || continue
            # Manifest entries are intentional globs, not literal strings.
            # shellcheck disable=SC2053
            if [[ "$changed" == $pattern ]]; then
                matched=true
                MAPPING_LINES+=("$changed <= $pattern => $suite_spec")
                if [[ -z "$suite_spec" ]]; then
                    FULL_MATRIX=true
                    FULL_REASONS+=("mapping '$pattern' for '$changed' has no suite policy")
                    continue
                fi
                case "$suite_spec" in
                    @full)
                        FULL_MATRIX=true
                        FULL_REASONS+=("'$changed' matches full-matrix rule '$pattern'")
                        ;;
                    @ignore)
                        ;;
                    @self)
                        append_selected_suite "$changed" "$changed" "$pattern"
                        ;;
                    *)
                        set -f
                        for suite_glob in $suite_spec; do
                            set +f
                            found_suite=false
                            while IFS= read -r suite; do
                                [[ -n "$suite" ]] || continue
                                found_suite=true
                                append_selected_suite "$suite" "$changed" "$pattern"
                            done < <(compgen -G "$suite_glob" | LC_ALL=C sort || true)
                            if [[ "$found_suite" == "false" ]]; then
                                FULL_MATRIX=true
                                FULL_REASONS+=("mapping '$pattern' for '$changed' matched no suite for '$suite_glob'")
                            fi
                        done
                        set +f
                        ;;
                esac
            fi
        done < "$MANIFEST"
        if [[ "$matched" == "false" ]]; then
            FULL_MATRIX=true
            FULL_REASONS+=("unmapped changed path '$changed'")
        fi
    done
fi

if [[ -z "$EXECUTE_PLAN" && "$FULL_MATRIX" == "false" ]]; then
    append_selected_suite "tests/unit/test-suite-reachability.sh" "always" "always"
fi

# The PR unit lane is intentionally unit-only. Integration mappings remain
# covered by the separate integration gate, while local `make ci-changed` keeps
# its broader focused selection when this flag is not set.
if [[ -z "$EXECUTE_PLAN" && "$UNIT_ONLY" == "true" && ${#SELECTED_SUITES[@]} -gt 0 ]]; then
    declare -a UNIT_SUITES=()
    for suite in "${SELECTED_SUITES[@]}"; do
        if [[ "$suite" == tests/unit/* ]]; then
            UNIT_SUITES+=("$suite")
        fi
    done
    SELECTED_SUITES=()
    if [[ ${#UNIT_SUITES[@]} -gt 0 ]]; then
        SELECTED_SUITES=("${UNIT_SUITES[@]}")
    fi
fi

if [[ "$FULL_MATRIX" == "false" && ${#SELECTED_SUITES[@]} -gt 1 ]]; then
    declare -a SORTED_SUITES=()
    while IFS= read -r suite; do SORTED_SUITES+=("$suite"); done < <(
        printf '%s\n' "${SELECTED_SUITES[@]}" | LC_ALL=C sort -u
    )
    SELECTED_SUITES=("${SORTED_SUITES[@]}")
fi

if [[ -n "$PLAN_OUT" ]]; then
    if [[ -L "$PLAN_OUT" ]]; then
        echo "ERROR: refusing to write changed-scope plan to symlink: $PLAN_OUT" >&2
        exit 2
    fi
    PLAN_COMMIT_SHA="$(git rev-parse --verify HEAD 2>/dev/null || true)"
    if [[ ! "$PLAN_COMMIT_SHA" =~ ^[0-9a-f]{40}$ ]]; then
        FULL_MATRIX=true
        FULL_REASONS+=("cannot resolve tested commit SHA for changed-scope plan")
    else
        plan_mode="focused"
        [[ "$FULL_MATRIX" == "true" ]] && plan_mode="full"
        python3 -I -S - "$PLAN_OUT" "$PLAN_COMMIT_SHA" "$plan_mode" "$UNIT_ONLY" \
            ${SELECTED_SUITES[@]+"${SELECTED_SUITES[@]}"} <<'PY'
import json
import sys

plan_out, commit_sha, mode, unit_only_flag = sys.argv[1:5]
suites = sys.argv[5:] if mode == "focused" else []
payload = {
    "schema_version": 1,
    "commit_sha": commit_sha,
    "mode": mode,
    "unit_only": unit_only_flag == "true",
    "suites": suites,
}
with open(plan_out, "w", encoding="utf-8") as fh:
    fh.write(json.dumps(payload, separators=(",", ":")) + "\n")
PY
    fi
fi

if [[ "$FULL_MATRIX" == "true" ]]; then
    echo "Mode: full"
else
    echo "Mode: focused"
fi
if [[ -n "$PLAN_COMMIT_SHA" ]]; then
    echo "Commit: $PLAN_COMMIT_SHA"
fi
echo "Changed files:"
if [[ ${#CHANGED_FILES[@]} -eq 0 ]]; then
    echo "  - (none)"
else
    for changed in "${CHANGED_FILES[@]}"; do echo "  - $changed"; done
fi

if [[ ${#MAPPING_LINES[@]} -gt 0 ]]; then
    echo "Mappings:"
    for mapping in "${MAPPING_LINES[@]}"; do echo "  - $mapping"; done
fi

if [[ "$FULL_MATRIX" == "true" ]]; then
    echo "Reasons:"
    for reason in ${FULL_REASONS[@]+"${FULL_REASONS[@]}"}; do echo "  - $reason"; done
    if [[ "$UNIT_ONLY" == "true" ]]; then
        echo "Command: make test-unit-deep"
    else
        echo "Command: make ci-local"
    fi
    [[ "$LIST_ONLY" == "true" ]] && exit 0
    if [[ "$UNIT_ONLY" == "true" ]]; then
        if [[ "$SKIP_SYNC_CHECK" != "true" ]]; then
            make sync-check
        fi
        if [[ "$SKIP_SMOKE" != "true" ]]; then
            make test-smoke
        fi
        exec make test-unit-deep
    fi
    # ci-local owns sync and smoke; running them here repeats both gates.
    exec make ci-local
fi

always_gates=""
if [[ "$SKIP_SYNC_CHECK" != "true" ]]; then
    always_gates="make sync-check"
fi
if [[ "$SKIP_SMOKE" != "true" ]]; then
    if [[ -n "$always_gates" ]]; then
        always_gates="$always_gates, make test-smoke"
    else
        always_gates="make test-smoke"
    fi
fi
echo "Always: ${always_gates:-(none)}"
echo "Selected suites:"
for suite in "${SELECTED_SUITES[@]}"; do echo "  - $suite"; done
[[ "$LIST_ONLY" == "true" ]] && exit 0

if [[ "$SKIP_SYNC_CHECK" != "true" ]]; then
    make sync-check
fi
if [[ "$SKIP_SMOKE" != "true" ]]; then
    make test-smoke
fi

declare -a SUITE_ARGS=()
for suite in "${SELECTED_SUITES[@]}"; do
    SUITE_ARGS+=("--suite=$suite")
done
bash tests/run-all-tests.sh "${SUITE_ARGS[@]}"
