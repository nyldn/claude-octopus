#!/bin/bash
# tests/helpers/test-framework.sh
# Comprehensive test framework for Claude Octopus
# Provides assertions, mocks, fixtures, hooks, and reporting

set -euo pipefail

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Test state
TEST_SUITE_NAME=""
TEST_CASE_NAME=""
TESTS_TOTAL=0
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_SKIPPED=0
TEST_START_TIME=0
TEST_SUITE_START_TIME=0

# Production Tangle writes are isolated in persistent Git worktrees. Unit tests
# default to in-place execution inside their disposable TEST_TMP_DIR instead, so
# ordinary behavior suites cannot leave registrations or octopus/run/* refs in the
# developer's real repository. The dedicated run-worktree suite explicitly unsets
# this variable to verify the production default.
OCTOPUS_TANGLE_RUN_WORKTREE="${OCTOPUS_TANGLE_RUN_WORKTREE:-false}"
export OCTOPUS_TANGLE_RUN_WORKTREE

# Fixture repos must not inherit the caller's repository (for example from a git
# hook), or every fixture git command would write to the caller's .git.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY

# Arrays for tracking
FAILED_TESTS=()
SKIPPED_TESTS=()

# Temporary directories
if [[ -z "${TEST_TMP_DIR:-}" ]]; then
    _octopus_test_temp_base="${TMPDIR:-/tmp}"
    case "$_octopus_test_temp_base" in
        /*) ;;
        *) _octopus_test_temp_base="$(pwd -P)/$_octopus_test_temp_base" ;;
    esac
    TEST_TMP_DIR="${_octopus_test_temp_base%/}/octopus-tests-$$"
    unset _octopus_test_temp_base
# Suites delete TEST_TMP_DIR on exit, so refuse a shared (sticky), root, home, or checkout directory.
elif [[ -k "$TEST_TMP_DIR" || "$TEST_TMP_DIR" -ef / || "$TEST_TMP_DIR" -ef "${HOME:-/}" || "$TEST_TMP_DIR" -ef "$(dirname -- "${BASH_SOURCE[0]}")/../.." ]]; then
    printf 'Refusing TEST_TMP_DIR=%s: tests delete this directory. Use a new, empty one.\n' "$TEST_TMP_DIR" >&2
    exit 2
fi
MOCK_BIN_DIR="$TEST_TMP_DIR/mock-bin"

# Hooks
BEFORE_EACH_HOOK=""
AFTER_EACH_HOOK=""
BEFORE_ALL_HOOK=""
AFTER_ALL_HOOK=""

#==============================================================================
# Test Suite Management
#==============================================================================

resolve_claude_skill_path() {
    local name="$1"
    local root="${PROJECT_ROOT:-$(pwd)}"

    name="${name%.md}"

    if [[ -f "$root/.claude/skills/${name}/SKILL.md" ]]; then
        printf '%s\n' "$root/.claude/skills/${name}/SKILL.md"
    elif [[ -f "$root/.claude/skills/${name}.md" ]]; then
        printf '%s\n' "$root/.claude/skills/${name}.md"
    else
        printf '%s\n' "$root/.claude/skills/${name}/SKILL.md"
    fi
}

# Static contract checks include only phase resources named by the entry.
# This reads shipped files without executing their fenced examples.
read_skill_contract() {
    local entry="$1" root="${PROJECT_ROOT:-$(pwd)}" name reference
    name="$(claude_skill_slug "$entry")"
    cat "$entry" || return 1
    printf '\n'
    while IFS= read -r reference; do
        reference="$root/skills/$name/references/$reference"
        [[ -f "$reference" ]] || return 1
        cat "$reference" || return 1
        printf '\n'
    done < <(
        # Relative Markdown links resolve beside the skill entry.
        grep -Eo "(skills/${name}/|\]\()references/[a-zA-Z0-9_.-]+\.md" "$entry" |
            sed 's#.*/##' | awk '!seen[$0]++'
    )
}

read_claude_skill_contract() {
    read_skill_contract "$(resolve_claude_skill_path "$1")"
}

claude_skill_slug() {
    local path="$1"
    local base
    base="$(basename "$path")"

    if [[ "$base" == "SKILL.md" ]]; then
        basename "$(dirname "$path")"
    else
        basename "$path" .md
    fi
}

list_claude_skill_files() {
    local root="${PROJECT_ROOT:-$(pwd)}"

    [[ -d "$root/.claude/skills" ]] || return 0

    {
        find "$root/.claude/skills" -maxdepth 1 -type f -name '*.md' -print 2>/dev/null
        find "$root/.claude/skills" -mindepth 2 -maxdepth 2 -type f -name 'SKILL.md' -print 2>/dev/null
    } | sort
}

resolve_claude_skill_template_path() {
    local name="$1"
    local root="${PROJECT_ROOT:-$(pwd)}"

    name="${name%.tmpl}"

    if [[ -f "$root/.claude/skills/${name}/${name}.tmpl" ]]; then
        printf '%s\n' "$root/.claude/skills/${name}/${name}.tmpl"
    elif [[ -f "$root/.claude/skills/${name}.tmpl" ]]; then
        printf '%s\n' "$root/.claude/skills/${name}.tmpl"
    else
        printf '%s\n' "$root/.claude/skills/${name}/${name}.tmpl"
    fi
}

test_suite() {
    local name="$1"
    TEST_SUITE_NAME="$name"
    TEST_SUITE_START_TIME=$(date +%s)

    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${BLUE}Test Suite: $name${NC}"
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"

    # Setup test environment
    mkdir -p "$TEST_TMP_DIR"
    mkdir -p "$MOCK_BIN_DIR"

    # Run before_all hook if defined
    if [[ -n "$BEFORE_ALL_HOOK" ]]; then
        eval "$BEFORE_ALL_HOOK"
    fi
}

# Opt-in instrumentation for tests/run-all-tests.sh --report-jsonl. Both are
# no-ops unless OCTO_LAST_CASE_FILE or OCTO_CASE_TIMING_FILE is set.
# shortcut: EPOCHREALTIME is wall-clock (bash 5+; whole seconds on bash 3.2),
# switch to a monotonic source if sub-second case timing must survive clock steps.
_octo_case_now_ms() {
    if [[ -n "${EPOCHREALTIME:-}" ]]; then
        local us="${EPOCHREALTIME/[.,]/}"
        echo $((us / 1000))
    else
        echo $(( $(date +%s) * 1000 ))
    fi
}

# Replace any invalid UTF-8 byte sequence with \ufffd while preserving valid
# UTF-8 characters (RFC 3629). Fast-paths pure ASCII with zero iteration.
_octo_sanitize_utf8_json() {
    local LC_ALL=C
    local s="$1"
    if [[ "$s" != *[![:ascii:]]* ]]; then
        printf '%s' "$s"
        return 0
    fi
    local out="" len=${#s} i=0 b0 b1 b2 b3
    while [[ $i -lt $len ]]; do
        printf -v b0 '%d' "'${s:i:1}"
        b0=$((b0 & 255))
        if [[ $b0 -ge 0 && $b0 -lt 128 ]]; then
            out+="${s:i:1}"
            i=$((i + 1))
        elif [[ $b0 -ge 194 && $b0 -le 223 && $((i + 1)) -lt $len ]]; then
            printf -v b1 '%d' "'${s:i+1:1}"
            b1=$((b1 & 255))
            if [[ $b1 -ge 128 && $b1 -le 191 ]]; then
                out+="${s:i:2}"
                i=$((i + 2))
            else
                out+='\ufffd'
                i=$((i + 1))
            fi
        elif [[ $b0 -ge 224 && $b0 -le 239 && $((i + 2)) -lt $len ]]; then
            printf -v b1 '%d' "'${s:i+1:1}"
            printf -v b2 '%d' "'${s:i+2:1}"
            b1=$((b1 & 255))
            b2=$((b2 & 255))
            if [[ $b2 -ge 128 && $b2 -le 191 ]] && {
                [[ $b0 -eq 224 && $b1 -ge 160 && $b1 -le 191 ]] ||
                [[ $b0 -eq 237 && $b1 -ge 128 && $b1 -le 159 ]] ||
                [[ $b0 -ne 224 && $b0 -ne 237 && $b1 -ge 128 && $b1 -le 191 ]]
            }; then
                out+="${s:i:3}"
                i=$((i + 3))
            else
                out+='\ufffd'
                i=$((i + 1))
            fi
        elif [[ $b0 -ge 240 && $b0 -le 244 && $((i + 3)) -lt $len ]]; then
            printf -v b1 '%d' "'${s:i+1:1}"
            printf -v b2 '%d' "'${s:i+2:1}"
            printf -v b3 '%d' "'${s:i+3:1}"
            b1=$((b1 & 255))
            b2=$((b2 & 255))
            b3=$((b3 & 255))
            if [[ $b2 -ge 128 && $b2 -le 191 && $b3 -ge 128 && $b3 -le 191 ]] && {
                [[ $b0 -eq 240 && $b1 -ge 144 && $b1 -le 191 ]] ||
                [[ $b0 -eq 244 && $b1 -ge 128 && $b1 -le 143 ]] ||
                [[ $b0 -ge 241 && $b0 -le 243 && $b1 -ge 128 && $b1 -le 191 ]]
            }; then
                out+="${s:i:4}"
                i=$((i + 4))
            else
                out+='\ufffd'
                i=$((i + 1))
            fi
        else
            out+='\ufffd'
            i=$((i + 1))
        fi
    done
    printf '%s' "$out"
}

# Print a string as a valid UTF-8 JSON string literal (same policy as
# report_json_str in tests/run-all-tests.sh: valid UTF-8 and C0 controls are
# preserved/escaped, invalid UTF-8 bytes become \ufffd). Pure bash so per-case
# instrumentation does not fork python3.
_octo_json_str() {
    local LC_ALL=C
    local s="$1" code oct hex ch
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\b'/\\b}"
    s="${s//$'\f'/\\f}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    if [[ "$s" == *[[:cntrl:]]* ]]; then
        for code in 1 2 3 4 5 6 7 11 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30 31 127; do
            printf -v oct '%o' "$code"
            printf -v ch '%b' "\\0$oct"
            if [[ "$s" == *"$ch"* ]]; then
                printf -v hex '%02x' "$code"
                s="${s//"$ch"/\\u00$hex}"
            fi
        done
    fi
    if [[ "$s" == *[![:ascii:]]* ]]; then
        s="$(_octo_sanitize_utf8_json "$s")"
    fi
    printf '"%s"' "$s"
}

_octo_case_started() {
    if [[ -n "${OCTO_LAST_CASE_FILE:-}" ]]; then
        # One JSON string on one line, so multi-line names survive. Reject
        # directory destinations (using mv -fT when supported, else -d guard)
        # so a temporary marker is never moved inside a directory.
        if [[ ! -d "$OCTO_LAST_CASE_FILE" ]]; then
            local tmp="$OCTO_LAST_CASE_FILE.${BASHPID:-$$}.$RANDOM"
            # Run in a subshell with SIGXFSZ ignored so write failures (e.g.
            # ulimit -f 0) cannot kill the suite or leave unflushed bytes in
            # Bash 3.2's parent stdio buffer.
            if ( trap '' XFSZ 2>/dev/null || true; _octo_json_str "$1"; printf '\n' ) > "$tmp" 2>/dev/null; then
                if ! mv -fT "$tmp" "$OCTO_LAST_CASE_FILE" 2>/dev/null; then
                    if [[ ! -d "$OCTO_LAST_CASE_FILE" ]] && mv -f "$tmp" "$OCTO_LAST_CASE_FILE" 2>/dev/null; then
                        :
                    else
                        rm -f "$tmp" 2>/dev/null || true
                    fi
                fi
            else
                rm -f "$tmp" 2>/dev/null || true
            fi
        fi
    fi
    if [[ -n "${OCTO_CASE_TIMING_FILE:-}" ]]; then
        _OCTO_CASE_OPEN=1
        _OCTO_CASE_START_MS="$(_octo_case_now_ms)"
    fi
}

# Record the first outcome of the open case as one JSONL line.
_octo_case_finished() {
    [[ -n "${OCTO_CASE_TIMING_FILE:-}" && "${_OCTO_CASE_OPEN:-0}" == 1 ]] || return 0
    _OCTO_CASE_OPEN=0
    [[ "${_OCTO_CASE_TIMING_BROKEN:-0}" == 0 ]] || return 0
    local duration=$(( $(_octo_case_now_ms) - ${_OCTO_CASE_START_MS:-0} ))
    [[ "$duration" -ge 0 ]] || duration=0
    if ! (
        trap '' XFSZ 2>/dev/null || true
        printf '{"case_name":%s,"status":"%s","duration_ms":%d}\n' \
            "$(_octo_json_str "$TEST_CASE_NAME")" "$1" "$duration" >> "$OCTO_CASE_TIMING_FILE"
    ) 2>/dev/null; then
        # A short write under ulimit -f can leave an unterminated JSON fragment;
        # discard the file and disable further appends so the runner never
        # advertises a corrupt cases_jsonl file.
        _OCTO_CASE_TIMING_BROKEN=1
        rm -f "$OCTO_CASE_TIMING_FILE" 2>/dev/null || : > "$OCTO_CASE_TIMING_FILE" 2>/dev/null || true
    fi
}

test_case() {
    local name="$1"
    TEST_CASE_NAME="$name"
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    TEST_START_TIME=$(date +%s)
    _octo_case_started "$name"

    echo -e "\n${BLUE}▶ $name${NC}"

    # Run before_each hook if defined
    if [[ -n "$BEFORE_EACH_HOOK" ]]; then
        eval "$BEFORE_EACH_HOOK"
    fi
}

test_pass() {
    TESTS_PASSED=$((TESTS_PASSED + 1))
    _octo_case_finished pass
    local duration=$(($(date +%s) - TEST_START_TIME))
    echo -e "${GREEN}  ✓ PASS${NC} (${duration}s)"

    # Run after_each hook if defined
    if [[ -n "$AFTER_EACH_HOOK" ]]; then
        eval "$AFTER_EACH_HOOK"
    fi
}

test_fail() {
    local message="$1"
    TESTS_FAILED=$((TESTS_FAILED + 1))
    FAILED_TESTS+=("$TEST_CASE_NAME: $message")
    _octo_case_finished fail
    local duration=$(($(date +%s) - TEST_START_TIME))
    echo -e "${RED}  ✗ FAIL${NC} (${duration}s)"
    echo -e "${RED}    $message${NC}"

    # Run after_each hook if defined
    if [[ -n "$AFTER_EACH_HOOK" ]]; then
        eval "$AFTER_EACH_HOOK"
    fi
}

test_skip() {
    local reason="$1"
    TESTS_SKIPPED=$((TESTS_SKIPPED + 1))
    SKIPPED_TESTS+=("$TEST_CASE_NAME: $reason")
    _octo_case_finished skip
    echo -e "${YELLOW}  ⊘ SKIP${NC} - $reason"
}

skip_if() {
    local condition="$1"
    local reason="$2"

    if eval "$condition"; then
        test_skip "$reason"
        return 0
    fi
    return 1
}

#==============================================================================
# Hooks
#==============================================================================

before_each() {
    BEFORE_EACH_HOOK="$1"
}

after_each() {
    AFTER_EACH_HOOK="$1"
}

before_all() {
    BEFORE_ALL_HOOK="$1"
}

after_all() {
    AFTER_ALL_HOOK="$1"
}

#==============================================================================
# Basic Assertions
#==============================================================================

assert_equals() {
    local expected="$1"
    local actual="$2"
    local message="${3:-Values not equal}"

    if [[ "$expected" == "$actual" ]]; then
        return 0
    else
        test_fail "$message\n      Expected: $expected\n      Actual:   $actual"
        return 1
    fi
}

assert_not_equals() {
    local not_expected="$1"
    local actual="$2"
    local message="${3:-Values should not be equal}"

    if [[ "$not_expected" != "$actual" ]]; then
        return 0
    else
        test_fail "$message\n      Both values: $actual"
        return 1
    fi
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local message="${3:-String not found}"

    if [[ "$haystack" == *"$needle"* ]]; then
        return 0
    else
        test_fail "$message\n      Looking for: $needle\n      In: ${haystack:0:100}..."
        return 1
    fi
}

assert_not_contains() {
    local haystack="$1"
    local needle="$2"
    local message="${3:-String should not be found}"

    if [[ "$haystack" != *"$needle"* ]]; then
        return 0
    else
        test_fail "$message\n      Found unwanted: $needle"
        return 1
    fi
}

assert_matches() {
    local string="$1"
    local pattern="$2"
    local message="${3:-Pattern not matched}"

    if [[ "$string" =~ $pattern ]]; then
        return 0
    else
        test_fail "$message\n      Pattern: $pattern\n      String: ${string:0:100}..."
        return 1
    fi
}

assert_true() {
    local condition="$1"
    local message="${2:-Condition is false}"

    if eval "$condition"; then
        return 0
    else
        test_fail "$message"
        return 1
    fi
}

assert_false() {
    local condition="$1"
    local message="${2:-Condition is true}"

    if ! eval "$condition"; then
        return 0
    else
        test_fail "$message"
        return 1
    fi
}

#==============================================================================
# File Assertions
#==============================================================================

assert_file_exists() {
    local file="$1"
    local message="${2:-File does not exist: $file}"

    if [[ -f "$file" ]]; then
        return 0
    else
        test_fail "$message"
        return 1
    fi
}

assert_file_not_exists() {
    local file="$1"
    local message="${2:-File should not exist: $file}"

    if [[ ! -f "$file" ]]; then
        return 0
    else
        test_fail "$message"
        return 1
    fi
}

assert_file_contains() {
    local file="$1"
    local pattern="$2"
    local message="${3:-Pattern not found in file: $file}"

    if [[ ! -f "$file" ]]; then
        test_fail "File does not exist: $file"
        return 1
    fi

    if grep -q "$pattern" "$file"; then
        return 0
    else
        test_fail "$message"
        return 1
    fi
}

assert_dir_exists() {
    local dir="$1"
    local message="${2:-Directory does not exist: $dir}"

    if [[ -d "$dir" ]]; then
        return 0
    else
        test_fail "$message"
        return 1
    fi
}

#==============================================================================
# Exit Code Assertions
#==============================================================================

assert_exit_code() {
    local expected="$1"
    local actual="$2"
    local message="${3:-Exit code mismatch}"

    if [[ "$expected" -eq "$actual" ]]; then
        return 0
    else
        test_fail "$message\n      Expected: $expected\n      Actual:   $actual"
        return 1
    fi
}

assert_success() {
    local exit_code="$1"
    local message="${2:-Command failed}"

    assert_exit_code 0 "$exit_code" "$message"
}

assert_failure() {
    local exit_code="$1"
    local message="${2:-Command should have failed}"

    if [[ "$exit_code" -ne 0 ]]; then
        return 0
    else
        test_fail "$message"
        return 1
    fi
}

#==============================================================================
# JSON Assertions
#==============================================================================

assert_json_equals() {
    local expected="$1"
    local actual="$2"
    local message="${3:-JSON values not equal}"

    # Normalize JSON (remove whitespace differences)
    local norm_expected norm_actual
    norm_expected=$(echo "$expected" | tr -d '[:space:]')
    norm_actual=$(echo "$actual" | tr -d '[:space:]')

    if [[ "$norm_expected" == "$norm_actual" ]]; then
        return 0
    else
        test_fail "$message\n      Expected: $expected\n      Actual:   $actual"
        return 1
    fi
}

assert_json_contains() {
    local json="$1"
    local key="$2"
    local expected_value="$3"
    local message="${4:-JSON key not found or value mismatch}"

    # Simple grep-based check (for basic cases)
    # In production, use jq for proper JSON parsing
    if grep -q "\"$key\".*:.*\"$expected_value\"" <<< "$json"; then
        return 0
    else
        test_fail "$message\n      Key: $key\n      Expected value: $expected_value"
        return 1
    fi
}

#==============================================================================
# Performance Assertions
#==============================================================================

assert_within_time() {
    local max_seconds="$1"
    local command="$2"
    local message="${3:-Command took too long}"

    local start_time end_time
    start_time=$(date +%s)
    eval "$command" >/dev/null 2>&1
    end_time=$(date +%s)
    local duration=$((end_time - start_time))

    if [[ "$duration" -le "$max_seconds" ]]; then
        return 0
    else
        test_fail "$message\n      Max time: ${max_seconds}s\n      Actual:   ${duration}s"
        return 1
    fi
}

#==============================================================================
# Mock Infrastructure
#==============================================================================

mock_command() {
    local command_name="$1"
    local mock_script="$2"

    # Create mock executable
    local mock_path="$MOCK_BIN_DIR/$command_name"
    cat > "$mock_path" <<EOF
#!/bin/bash
# Mock for $command_name
# Log invocation
echo "\$(date +%s) \$@" >> "$TEST_TMP_DIR/mock_${command_name}_calls.log"

# Increment call count
count=0
if [[ -f "$TEST_TMP_DIR/mock_${command_name}_count" ]]; then
    count=\$(cat "$TEST_TMP_DIR/mock_${command_name}_count")
fi
count=\$((count + 1))
echo "\$count" > "$TEST_TMP_DIR/mock_${command_name}_count"

# Execute mock script
$mock_script
EOF
    chmod +x "$mock_path"

    # Prepend mock directory to PATH
    export PATH="$MOCK_BIN_DIR:$PATH"

    # Initialize call count
    echo "0" > "$TEST_TMP_DIR/mock_${command_name}_count"
}

unmock_command() {
    local command_name="$1"

    # Remove mock
    rm -f "$MOCK_BIN_DIR/$command_name"

    # Clean up tracking files
    rm -f "$TEST_TMP_DIR/mock_${command_name}_calls.log"
    rm -f "$TEST_TMP_DIR/mock_${command_name}_count"
}

assert_mock_called() {
    local command_name="$1"
    local expected_times="${2:-1}"
    local message="${3:-Mock not called expected number of times}"

    local count_file="$TEST_TMP_DIR/mock_${command_name}_count"
    if [[ ! -f "$count_file" ]]; then
        test_fail "Mock $command_name was never set up"
        return 1
    fi

    local actual_count
    actual_count=$(cat "$count_file")
    if [[ "$actual_count" -eq "$expected_times" ]]; then
        return 0
    else
        test_fail "$message\n      Expected: $expected_times calls\n      Actual:   $actual_count calls"
        return 1
    fi
}

assert_mock_called_with() {
    local command_name="$1"
    local expected_args="$2"
    local message="${3:-Mock not called with expected arguments}"

    local log_file="$TEST_TMP_DIR/mock_${command_name}_calls.log"
    if [[ ! -f "$log_file" ]]; then
        test_fail "Mock $command_name has no call log"
        return 1
    fi

    if grep -q "$expected_args" "$log_file"; then
        return 0
    else
        test_fail "$message\n      Expected args: $expected_args\n      Calls:\n$(cat "$log_file")"
        return 1
    fi
}

get_mock_call_args() {
    local command_name="$1"
    local call_number="${2:-1}"

    local log_file="$TEST_TMP_DIR/mock_${command_name}_calls.log"
    if [[ ! -f "$log_file" ]]; then
        echo ""
        return 1
    fi

    sed -n "${call_number}p" "$log_file" | cut -d' ' -f2-
}

#==============================================================================
# Fixture Management
#==============================================================================

load_fixture() {
    local fixture_name="$1"
    local fixtures_dir="${FIXTURES_DIR:-$(dirname "$0")/../fixtures}"
    local fixture_path="$fixtures_dir/$fixture_name"

    if [[ -f "$fixture_path" ]]; then
        cat "$fixture_path"
    else
        echo "ERROR: Fixture not found: $fixture_path" >&2
        return 1
    fi
}

create_temp_file() {
    local content="$1"
    local filename="${2:-temp_$$_$RANDOM.txt}"

    local temp_file="$TEST_TMP_DIR/$filename"
    echo "$content" > "$temp_file"
    echo "$temp_file"
}

#==============================================================================
# Test Report Generation
#==============================================================================

test_summary() {
    local suite_duration=$(($(date +%s) - TEST_SUITE_START_TIME))

    echo -e "\n${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "${BLUE}Test Summary: $TEST_SUITE_NAME${NC}"
    echo -e "${BLUE}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "Total:   $TESTS_TOTAL"
    echo -e "${GREEN}Passed:  $TESTS_PASSED${NC}"
    echo -e "${RED}Failed:  $TESTS_FAILED${NC}"
    echo -e "${YELLOW}Skipped: $TESTS_SKIPPED${NC}"
    echo -e "Duration: ${suite_duration}s"

    if [[ ${#FAILED_TESTS[@]} -gt 0 ]]; then
        echo -e "\n${RED}Failed Tests:${NC}"
        for failed in "${FAILED_TESTS[@]}"; do
            echo -e "${RED}  • $failed${NC}"
        done
    fi

    if [[ ${#SKIPPED_TESTS[@]} -gt 0 ]]; then
        echo -e "\n${YELLOW}Skipped Tests:${NC}"
        for skipped in "${SKIPPED_TESTS[@]}"; do
            echo -e "${YELLOW}  • $skipped${NC}"
        done
    fi

    # Run after_all hook if defined
    if [[ -n "$AFTER_ALL_HOOK" ]]; then
        eval "$AFTER_ALL_HOOK"
    fi

    # Cleanup
    cleanup_test_environment

    # Exit with failure if any tests failed
    if [[ $TESTS_FAILED -gt 0 ]]; then
        exit 1
    fi
}

generate_junit_xml() {
    local output_file="${1:-test-results.xml}"
    local suite_duration=$(($(date +%s) - TEST_SUITE_START_TIME))

    cat > "$output_file" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<testsuite name="$TEST_SUITE_NAME" tests="$TESTS_TOTAL" failures="$TESTS_FAILED" skipped="$TESTS_SKIPPED" time="$suite_duration">
EOF

    # Add test cases (simplified - in production, track each test individually)
    for failed in "${FAILED_TESTS[@]}"; do
        cat >> "$output_file" <<EOF
  <testcase name="$failed" time="0">
    <failure message="Test failed">$failed</failure>
  </testcase>
EOF
    done

    echo "</testsuite>" >> "$output_file"

    echo -e "\n${BLUE}JUnit XML report written to: $output_file${NC}"
}

#==============================================================================
# Cleanup
#==============================================================================

cleanup_test_environment() {
    local fixture_dir="${1:-$TEST_TMP_DIR}"
    # Remove temporary directories (includes all mocks)
    if [[ -d "$fixture_dir" ]]; then
        # Sealed read-only fixture templates need write access back first.
        rm -rf -- "$fixture_dir" 2>/dev/null || {
            chmod -R u+rwX -- "$fixture_dir" 2>/dev/null || true
            rm -rf -- "$fixture_dir"
        }
    fi
}

# Trap to ensure cleanup on exit
trap cleanup_test_environment EXIT

# Call as the suite's last command. Run every case group in a separate shell
# under the Council session supervisor so teardown stops all descendants even
# after a group fails, Ctrl-C, or caller-group SIGKILL.
run_isolated_test_groups() {
    if [[ "${1:-}" == --supervised ]]; then
        shift
    fi
    if [[ $# -eq 0 ]]; then
        printf 'run_isolated_test_groups requires at least one group\n' >&2
        return 1
    fi
    if [[ -z "${_CT_SUPERVISED_ROOT:-}" || "$_CT_SUPERVISED_ROOT" != "${TMPDIR:-}" ]]; then
        local _supervisor_bash="$BASH"
        if ! "$_supervisor_bash" -c : >/dev/null 2>&1; then
            _supervisor_bash="$(command -v bash)"
        fi
        exec python3 -S "$SCRIPT_DIR/../fixtures/council_command/supervise.py" "$_supervisor_bash" "$0"
    fi

    local group result=0 failed_groups="" _test_group_root="" _test_group_pid=""
    trap _cleanup_test_groups EXIT
    trap '_cleanup_test_groups; trap - EXIT INT; kill -INT $$' INT
    trap '_cleanup_test_groups; trap - EXIT TERM; kill -TERM $$' TERM
    trap '_cleanup_test_groups; trap - EXIT HUP; kill -HUP $$' HUP
    _test_group_root="$(mktemp -d "${TMPDIR:-/tmp}/octopus-groups.XXXXXX")"
    set -m

    for group in "$@"; do
        (
            set +m
            TMPDIR="$_test_group_root/$group"
            TEST_TMP_DIR="$TMPDIR/tests"
            MOCK_BIN_DIR="$TEST_TMP_DIR/mock-bin"
            trap cleanup_test_environment EXIT
            mkdir -p "$TMPDIR"
            export TMPDIR
            "$group"
        ) </dev/null &
        _test_group_pid=$!
        if ! wait "$_test_group_pid"; then
            result=1
            failed_groups="$failed_groups $group"
        fi
        _stop_test_group "$_test_group_pid"
        _test_group_pid=""
    done

    if [[ "$result" -ne 0 ]]; then
        printf 'Failed test groups:%s\n' "$failed_groups" >&2
    fi
    exit "$result"
}

_stop_test_group() {
    kill -KILL -- "-$1" 2>/dev/null || true
    wait "$1" 2>/dev/null || true
}

_cleanup_test_groups() {
    trap '' INT TERM HUP
    local pid
    # A signal can arrive while Bash is starting a group, before $! is saved.
    for pid in ${_test_group_pid:-$(jobs -p)}; do
        _stop_test_group "$pid"
    done
    if [[ -n "$_test_group_root" ]]; then
        cleanup_test_environment "$_test_group_root"
    fi
    if declare -F cleanup_test_group_fixtures >/dev/null; then
        cleanup_test_group_fixtures
    fi
    if [[ -z "${_CT_SUPERVISED_ROOT:-}" || "${TEST_TMP_DIR:-}" != "$_CT_SUPERVISED_ROOT" ]]; then
        cleanup_test_environment
    fi
}

#==============================================================================
# Helper Functions
#==============================================================================

run_test() {
    local test_function="$1"
    test_case "$test_function"

    if $test_function; then
        test_pass
    else
        # test_fail already called within test function
        :
    fi
}

# Put a `codex` on PATH that reports VERSION and otherwise does nothing, so a
# hermetic suite clears the Codex model version gate without an installed CLI.
use_stub_codex_version() {
    local dir="$TEST_TMP_DIR/stub-codex-$1"
    mkdir -p "$dir"
    printf '#!/bin/sh\n[ "$1" = --version ] && echo "codex-cli %s"\nexit 0\n' "$1" > "$dir/codex"
    chmod +x "$dir/codex"
    export PATH="$dir:$PATH"
}

# Export functions for use in test scripts
export -f test_suite test_case test_pass test_fail test_skip skip_if
export -f _octo_json_str _octo_case_now_ms _octo_case_started _octo_case_finished
export -f before_each after_each before_all after_all
export -f assert_equals assert_not_equals assert_contains assert_not_contains
export -f assert_matches assert_true assert_false
export -f assert_file_exists assert_file_not_exists assert_file_contains assert_dir_exists
export -f assert_exit_code assert_success assert_failure
export -f assert_json_equals assert_json_contains
export -f assert_within_time
export -f mock_command unmock_command assert_mock_called assert_mock_called_with get_mock_call_args
export -f load_fixture create_temp_file use_stub_codex_version
export -f test_summary generate_junit_xml cleanup_test_environment run_test
