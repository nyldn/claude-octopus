#!/usr/bin/env bash
set -euo pipefail

# Run each contract in its own shell state and temporary directory. A group can
# retain its own framework summary, traps, mocks, and errexit behavior.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-test.XXXXXX")" || exit 1
cleanup_suite() {
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
trap cleanup_suite EXIT
export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group_root="$suite_tmp/$1"
    export HOME="$group_root/home" TMPDIR="$group_root/tmp"
    export TEST_TMP_DIR="$group_root/test" WORKSPACE_DIR="$HOME/.claude-octopus"
    export CLAUDE_OCTOPUS_WORKSPACE="$WORKSPACE_DIR"
    export CLAUDE_PLUGIN_DATA="$group_root/plugin-data" CODEX_HOME="$group_root/codex"
    mkdir -p "$HOME" "$TMPDIR"
}

group_failures=0
record_group() {
    if (( $2 == 130 )); then
        if ! cleanup_suite; then
            printf 'Warning: failed to clean up %s after interruption\n' "$suite_tmp" >&2
        fi
        trap - EXIT
        exit 130
    fi
    if (( $2 != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$1" "$2" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Security functions
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Test Suite: Security Functions (v7.9.0)
# Tests URL validation, content wrapping, and security framing functions

# Note: no set -e — test has its own pass/fail tracking,
# and set -e + grep pipes cause SIGPIPE exits


# Counters
# Script directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Security Functions (v7.9.0)"

set +o pipefail  # restore: original did not use pipefail


# NOTE: orchestrate.sh has a main execution block that runs on source,
# so we use grep-based static analysis for function existence checks
# and extract individual functions for runtime tests.
# Functions decomposed to lib/ in v9.7.7+
ALL_SRC=$(mktemp)
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null
ORCHESTRATE_SH="$ALL_SRC"

# Helper functions
pass() { test_case "$1"; test_pass; }

fail() { test_case "$1"; test_fail "${2:-$1}"; }

warn() { echo "$1"; }

info() { echo "$1"; }

#==============================================================================
# Test: validate_external_url function exists
#==============================================================================
test_validate_url_function_exists() {
    info "\n=== Testing: validate_external_url function exists ==="
    
    if grep -q "validate_external_url()" "$ALL_SRC"; then
        pass "validate_external_url function defined"
    else
        fail "validate_external_url function NOT found"
    fi
}

#==============================================================================
# Test: URL validation rejects HTTP
#==============================================================================
test_url_rejects_http() {
    info "\n=== Testing: URL validation rejects HTTP ==="

    # Execute the production guard.
    if ! validate_external_url "http://example.com/" >/dev/null 2>&1; then
        pass "HTTP URLs are rejected (HTTPS required)"
    else
        fail "HTTP URLs should be rejected"
    fi
}

#==============================================================================
# Test: URL validation rejects localhost
#==============================================================================
test_url_rejects_localhost() {
    info "\n=== Testing: URL validation rejects localhost ==="

    if ! validate_external_url "https://localhost/" >/dev/null 2>&1; then
        pass "localhost URLs are rejected"
    else
        fail "localhost URLs should be rejected"
    fi
}

#==============================================================================
# Test: URL validation rejects private IPs (127.0.0.1)
#==============================================================================
test_url_rejects_loopback() {
    info "\n=== Testing: URL validation rejects loopback IP ==="

    if ! validate_external_url "https://127.0.0.1/" >/dev/null 2>&1; then
        pass "127.0.0.1 URLs are rejected"
    else
        fail "127.0.0.1 URLs should be rejected"
    fi
}

#==============================================================================
# Test: URL validation rejects private IPs (10.x.x.x)
#==============================================================================
test_url_rejects_private_10() {
    info "\n=== Testing: URL validation rejects 10.x.x.x private IPs ==="

    if ! validate_external_url "https://10.2.3.4/" >/dev/null 2>&1; then
        pass "10.x.x.x private IPs are rejected"
    else
        fail "10.x.x.x private IPs should be rejected"
    fi
}

#==============================================================================
# Test: URL validation rejects private IPs (192.168.x.x)
#==============================================================================
test_url_rejects_private_192() {
    info "\n=== Testing: URL validation rejects 192.168.x.x private IPs ==="

    if ! validate_external_url "https://192.168.1.2/" >/dev/null 2>&1; then
        pass "192.168.x.x private IPs are rejected"
    else
        fail "192.168.x.x private IPs should be rejected"
    fi
}

#==============================================================================
# Test: URL validation rejects metadata endpoints
#==============================================================================
test_url_rejects_metadata() {
    info "\n=== Testing: URL validation rejects cloud metadata endpoints ==="

    if ! validate_external_url "https://169.254.169.254/" >/dev/null 2>&1; then
        pass "Cloud metadata endpoints (169.254.169.254) are rejected"
    else
        fail "Cloud metadata endpoints should be rejected"
    fi
}

#==============================================================================
# Test: URL validation rejects overly long URLs
#==============================================================================
test_url_rejects_long_urls() {
    info "\n=== Testing: URL validation rejects URLs > 2000 chars ==="

    if grep -A 40 'validate_external_url()' "$ORCHESTRATE_SH" | grep -qi '2000\|length\|too long'; then
        pass "URLs exceeding 2000 characters are rejected"
    else
        fail "Overly long URLs should be rejected"
    fi
}

#==============================================================================
# Test: workspace paths respect directory boundaries
#==============================================================================
test_workspace_path_boundaries() {
    info "\n=== Testing: workspace path safe prefixes require directory boundaries ==="
    test_case "Workspace safe prefixes require an exact path or slash boundary"

    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/validation.sh"
    local fixture_home="/safe/octopus-security-home-$$"

    if HOME="$fixture_home" validate_workspace_path "$fixture_home/workspace" >/dev/null 2>&1 \
       && HOME="$fixture_home" validate_workspace_path "/tmp/octopus-workspace" >/dev/null 2>&1 \
       && ! HOME="$fixture_home" validate_workspace_path "${fixture_home}-sibling/workspace" >/dev/null 2>&1 \
       && ! HOME="$fixture_home" validate_workspace_path "/tmp-escape/workspace" >/dev/null 2>&1 \
       && ! HOME="$fixture_home" validate_workspace_path "/var/tmp-escape/workspace" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "Workspace validation accepted a similarly-prefixed unsafe path"
    fi
}

#==============================================================================
# Test: transform_twitter_url function exists
#==============================================================================
test_transform_twitter_function_exists() {
    info "\n=== Testing: transform_twitter_url function exists ==="
    
    if grep -q "transform_twitter_url()" "$ALL_SRC"; then
        pass "transform_twitter_url function defined"
    else
        fail "transform_twitter_url function NOT found"
    fi
}

#==============================================================================
# Test: wrap_untrusted_content function exists
#==============================================================================
test_wrap_content_function_exists() {
    info "\n=== Testing: wrap_untrusted_content function exists ==="
    
    if grep -q "wrap_untrusted_content()" "$ALL_SRC"; then
        pass "wrap_untrusted_content function defined"
    else
        fail "wrap_untrusted_content function NOT found"
    fi
}

#==============================================================================
# Test: Security framing skill file exists
#==============================================================================
test_security_skill_exists() {
    info "\n=== Testing: skill-security-framing.md exists ==="
    
    if [[ -f "$(resolve_claude_skill_path "skill-security-framing")" ]]; then
        pass "skill-security-framing.md exists"
    else
        fail "skill-security-framing.md NOT found"
    fi
}

#==============================================================================
# Test: Security skill has proper frontmatter
#==============================================================================
test_security_skill_frontmatter() {
    info "\n=== Testing: skill-security-framing.md has valid frontmatter ==="
    
    local skill_file
    skill_file="$(resolve_claude_skill_path "skill-security-framing")"
    
    if [[ ! -f "$skill_file" ]]; then
        fail "skill-security-framing.md not found - skipping frontmatter test"
        return
    fi
    
    # Check opening delimiter
    if head -n 1 "$skill_file" | grep -q "^---$"; then
        pass "Has opening YAML delimiter"
    else
        fail "Missing opening YAML delimiter"
    fi
    
    # Check for name field
    if grep -q "^name:" "$skill_file"; then
        pass "Has 'name' field"
    else
        fail "Missing 'name' field"
    fi
    
    # Check for description field
    if grep -q "^description:" "$skill_file"; then
        pass "Has 'description' field"
    else
        fail "Missing 'description' field"
    fi
}

#==============================================================================
# Test: Security skill documents URL validation
#==============================================================================
test_security_skill_url_docs() {
    info "\n=== Testing: Security skill documents URL validation ==="
    
    local skill_file
    skill_file="$(resolve_claude_skill_path "skill-security-framing")"
    
    if [[ ! -f "$skill_file" ]]; then
        fail "skill-security-framing.md not found"
        return
    fi
    
    if grep -qi "validate.*url\|url.*validation" "$skill_file"; then
        pass "Documents URL validation"
    else
        fail "Should document URL validation"
    fi
}

#==============================================================================
# Test: Security skill documents content wrapping
#==============================================================================
test_security_skill_wrapping_docs() {
    info "\n=== Testing: Security skill documents content wrapping ==="
    
    local skill_file
    skill_file="$(resolve_claude_skill_path "skill-security-framing")"
    
    if [[ ! -f "$skill_file" ]]; then
        fail "skill-security-framing.md not found"
        return
    fi
    
    if grep -qi "untrusted.*content\|security.*frame\|wrap" "$skill_file"; then
        pass "Documents content wrapping/security framing"
    else
        fail "Should document content wrapping"
    fi
}

#==============================================================================
# Main test execution
#==============================================================================
echo "================================================================"
echo "  Security Functions Test Suite (v7.9.0)"
echo "================================================================"
echo

cd "$PROJECT_ROOT" || exit 1

# Function existence tests
test_validate_url_function_exists
test_transform_twitter_function_exists
test_wrap_content_function_exists

# Exercise the source-safe production URL validator without network access.
source "$PROJECT_ROOT/scripts/lib/validation.sh"
for url in 'https' 'https://' 'http://example.com/' 'https://localhost/' 'https://127.0.0.1/' \
    'https://10.2.3.4/' 'https://192.168.1.2/' 'https://169.254.169.254/' \
    'https://example.com@127.0.0.1/' 'https://127.0.0.1#x/' 'https://[::1]/' \
    'https://user@example.com/' 'https://example.com/#section' \
    'https://[::ffff:127.0.0.1]/' 'https://127.1/' 'https://2130706433/' \
    'https://0177.0.0.1/' 'https://0x7f000001/' 'https://127.0.0.2/' \
    'https://localhost./' 'https://foo.localhost/' 'https://%31%32%37.0.0.1/' \
    'https://example.com:0/' 'https://example.com:65536/' 'https://example.com:abc/'; do
    test_case "Reject unsafe URL: $url"
    if validate_external_url "$url" >/dev/null 2>&1; then test_fail "unsafe URL accepted"; else test_pass; fi
done
for url in 'https://example.com/' 'https://example.com:443/a?x=y' 'https://8.8.8.8/' \
    'https://0xdead.example.com/' 'https://127.example.com/' 'https://0.example.com/' \
    'https://10.example.com/' 'https://192.168.example.com/' 'https://169.254.example.com/'; do
    test_case "Accept public URL: $url"
    if result=$(validate_external_url "$url") && [[ "$result" == "$url" ]]; then test_pass; else test_fail "public URL rejected"; fi
done

# URL validation tests
test_url_rejects_http
test_url_rejects_localhost
test_url_rejects_loopback
test_url_rejects_private_10
test_url_rejects_private_192
test_url_rejects_metadata
test_url_rejects_long_urls
test_workspace_path_boundaries

# Security skill tests
test_security_skill_exists
test_security_skill_frontmatter
test_security_skill_url_docs
test_security_skill_wrapping_docs

# Summary
echo
echo "================================================================"
echo "  Test Results Summary"
echo "================================================================"
echo
test_summary
)
group_status=$?
set -e
record_group security-functions "$group_status"

# Confined read
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Descriptor reads must reject replacement links and bound long single lines.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Confined preview reader"
test_case "descriptor confinement, replacement races, and bounded reads"
if PYTHONDONTWRITEBYTECODE=1 python3 - "$SCRIPT_DIR/../../scripts/helpers/confined-read.py" "$TEST_TMP_DIR" <<'PY'
import importlib.util
import os
from pathlib import Path
import sys
from unittest.mock import patch

spec = importlib.util.spec_from_file_location("confined_read", sys.argv[1])
reader = importlib.util.module_from_spec(spec)
spec.loader.exec_module(reader)
root = Path(sys.argv[2]).resolve() / "corpus"
root.mkdir()
secret = root.parent / "secret"
secret.write_text("EXTERNAL_SECRET")
target = root / "report.md"
target.write_text("safe preview\n")
assert reader.read_preview(str(root), str(target), 100, 80) == "safe preview\n"

# Linux path descriptors need search permission, not directory-list permission.
if hasattr(os, 'O_PATH') and os.geteuid() != 0:
    ancestor = root.parent / 'search-only'
    searchable_root = ancestor / 'readable'
    searchable_root.mkdir(parents=True)
    readable = searchable_root / 'report.md'
    readable.write_text('reachable without listing ancestors')
    ancestor.chmod(0o100)
    try:
        assert readable.read_text() == 'reachable without listing ancestors'
        assert reader.read_preview(str(searchable_root), str(readable), 100, 80) == readable.read_text()
    finally:
        ancestor.chmod(0o700)

def rejects(path):
    try:
        reader.read_preview(str(root), str(path), 100, 80)
    except (OSError, ValueError):
        return
    raise AssertionError("unsafe path accepted")

rejects(secret)
target.unlink()
target.symlink_to(secret)
rejects(target)
target.unlink()
target.write_text("safe preview")
real_open = os.open

def replace_before_open(path, flags, **kwargs):
    if path == "report.md":
        target.unlink()
        target.symlink_to(secret)
    return real_open(path, flags, **kwargs)

# The swap occurs after the directory was opened, exactly before the leaf open.
with patch.object(reader.os, "open", replace_before_open):
    rejects(target)
target.unlink()
target.write_text("safe preview")
directory = root / "nested"
directory.mkdir()
(directory / "report.md").write_text("safe nested")
outside = root.parent / "external"
outside.mkdir()
(outside / "report.md").write_text("EXTERNAL_SECRET")

def replace_directory(path, flags, **kwargs):
    if path == "nested":
        directory.rename(root / "original")
        directory.symlink_to(outside)
    return real_open(path, flags, **kwargs)

with patch.object(reader.os, "open", replace_directory):
    rejects(directory / "report.md")

target.write_text("x" * 2000000)
assert len(reader.read_preview(str(root), str(target), 16384, 80)) == 16384
target.write_text("a\n" * 100)
assert reader.read_preview(str(root), str(target), 1000, 80).count("\n") == 79
target.unlink()
os.mkfifo(target)
rejects(target)
PY
then test_pass
else test_fail "confined read regression failed"
fi
test_summary
)
group_status=$?
set -e
record_group confined-read "$group_status"

# Persona confined content
set +e
(
prepare_group 3 || exit 1
set +uo pipefail
# Persona prompt reads must keep the approved root through replacement races.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/../../scripts/lib/personas.sh"
test_suite "Persona confined content"
fixture=$(cd -P "$TEST_TMP_DIR" && pwd)
export WORKSPACE_DIR="$fixture/workspace"
pack_dir="$fixture/pack"
outside="$fixture/external"
mkdir -p "$pack_dir" "$outside" "$WORKSPACE_DIR/.octo"
printf 'name: pack\npersonas:\n  - file: persona.md\n    replaces: debugger\n' > "$pack_dir/pack.yaml"
cp "$pack_dir/pack.yaml" "$outside/pack.yaml"
printf 'safe persona\n' > "$pack_dir/persona.md"
printf 'external-secret-marker\n' > "$outside/persona.md"
printf '{"pack":{"dir":"%s","persona_count":1}}\n' "$pack_dir" > "$WORKSPACE_DIR/.octo/active-packs.json"
export OCTOPUS_PERSONA_PACKS="$pack_dir"
test_case "approved regular persona contents reach the prompt reader"
if [[ "$(get_persona_override_content debugger)" == 'safe persona' ]]; then test_pass
else test_fail "regular persona content missing"
fi

test_case "persona replacement after resolution cannot disclose a secret"
eval "$(declare -f resolve_persona_file | sed '1s/resolve_persona_file/original_resolve_persona_file/')"
resolve_persona_file() {
    local path
    path=$(original_resolve_persona_file "$@") || return 1
    rm "$pack_dir/persona.md"
    ln -s "$outside/persona.md" "$pack_dir/persona.md"
    printf '%s\n' "$path"
}
content=$(get_persona_override_content debugger)
if [[ "$content" != *'external-secret-marker'* ]]; then test_pass
else test_fail "persona reader reopened the replaced pathname"
fi
eval "$(declare -f original_resolve_persona_file | sed '1s/original_resolve_persona_file/resolve_persona_file/')"
rm "$pack_dir/persona.md"
printf 'safe persona\n' > "$pack_dir/persona.md"

test_case "pack replacement after approval cannot change the trusted root"
eval "$(declare -f persona_pack_approved_root | sed '1s/persona_pack_approved_root/original_persona_pack_approved_root/')"
persona_pack_approved_root() {
    original_persona_pack_approved_root "$@" || return 1
    mv "$pack_dir" "$fixture/original-pack"
    ln -s "$outside" "$pack_dir"
}
content=$(get_persona_override_content debugger)
if [[ "$content" != *'external-secret-marker'* ]]; then test_pass
else test_fail "pack replacement changed the approved root"
fi
test_summary
)
group_status=$?
set -e
record_group persona-confined-content "$group_status"

# Sentinel
set +e
(
prepare_group 4 || exit 1
set +uo pipefail
# Tests sentinel work monitor (v8.18.0)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Sentinel Work Monitor"

test_sentinel_disabled_by_default() {
    test_case "Sentinel is disabled by default"

    local stub_bin="$TEST_TMP_DIR/sentinel-default-bin"
    local gh_log="$TEST_TMP_DIR/sentinel-default-gh.log"
    mkdir -p "$stub_bin"
    cat > "$stub_bin/gh" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$SENTINEL_DEFAULT_GH_LOG"
exit 99
SH
    chmod +x "$stub_bin/gh"

    local output
    output=$(env -u OCTOPUS_SENTINEL_ENABLED PATH="$stub_bin:$PATH" SENTINEL_DEFAULT_GH_LOG="$gh_log" \
        "$PROJECT_ROOT/scripts/orchestrate.sh" sentinel 2>&1) || true

    if [[ ! -s "$gh_log" ]] && echo "$output" | grep -qi "disabled\|OCTOPUS_SENTINEL_ENABLED"; then
        test_pass
    else
        test_fail "Expected disabled message without invoking gh, got: ${output:0:200}"
    fi
}

test_sentinel_requires_gh() {
    test_case "Sentinel reports when gh CLI is missing"

    local output
    cat > "$TEST_TMP_DIR/no-gh.sh" <<'BASH_FIXTURE'
command() {
    if [[ "$#" == 2 && "$1" == -v && "$2" == gh ]]; then
        return 1
    fi
    builtin command "$@"
}
BASH_FIXTURE
    output=$(OCTOPUS_SENTINEL_ENABLED=true BASH_ENV="$TEST_TMP_DIR/no-gh.sh" \
        "$PROJECT_ROOT/scripts/orchestrate.sh" sentinel 2>&1) || true

    # Keep the existing output contract when the CLI is unavailable.
    if echo "$output" | grep -qi "requires GitHub CLI"; then
        test_pass
    else
        test_fail "Expected sentinel missing-gh error, got: ${output:0:200}"
    fi
}

test_sentinel_help() {
    test_case "Sentinel --help shows usage"

    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" sentinel --help 2>&1) || true

    if echo "$output" | grep -qi "sentinel\|usage\|OCTOPUS_SENTINEL_ENABLED"; then
        test_pass
    else
        test_fail "Expected help output, got: ${output:0:200}"
    fi
}

test_sentinel_command_registered() {
    test_case "Sentinel command is registered in plugin.json"

    if grep -q "sentinel.md" "$PROJECT_ROOT/.claude-plugin/plugin.json"; then
        test_pass
    else
        test_fail "sentinel.md not found in plugin.json commands"
    fi
}

test_sentinel_command_file_exists() {
    test_case "Sentinel command file exists"

    if [[ -f "$PROJECT_ROOT/commands/sentinel.md" ]]; then
        test_pass
    else
        test_fail "sentinel.md command file not found"
    fi
}

test_sentinel_dry_run_no_crash() {
    test_case "Dry-run probe still works with sentinel code present"

    local output exit_code
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1) && exit_code=$? || exit_code=$?
    if [[ $exit_code -eq 130 ]]; then
        exit 130
    fi

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run probe failed with exit code $exit_code: ${output:0:200}"
    fi
}

# Run all tests
test_sentinel_disabled_by_default
test_sentinel_requires_gh
test_sentinel_help
test_sentinel_command_registered
test_sentinel_command_file_exists
test_sentinel_dry_run_no_crash

test_summary
)
group_status=$?
set -e
record_group sentinel "$group_status"

(( group_failures == 0 ))
