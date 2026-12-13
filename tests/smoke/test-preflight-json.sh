#!/usr/bin/env bash
set -euo pipefail

_c9_orig_pwd="$(pwd -P)"
_c9_suite_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_c9_suite_dir_arg" == "${BASH_SOURCE[0]}" ]] && _c9_suite_dir_arg="."
case "$_c9_suite_dir_arg" in
    /*) ;;
    *) _c9_suite_dir_arg="${_c9_orig_pwd%/}/$_c9_suite_dir_arg" ;;
esac
_C9_SUITE_DIR="$(CDPATH='' cd -P -- "$_c9_suite_dir_arg" && pwd -P)"
unset _c9_orig_pwd _c9_suite_dir_arg

# shellcheck source=tests/helpers/c9-group-supervisor.sh
source "$_C9_SUITE_DIR/../helpers/c9-group-supervisor.sh"
c9_supervisor_init

# Preflight json
c9_begin_group preflight-json
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group preflight-json || exit 1
set +uo pipefail
# Smoke tests for scripts/helpers/preflight.sh --json mode.
# Validates: exit code 0, valid JSON, required keys, embedded versions object structure.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "preflight.sh --json"

PREFLIGHT="$PROJECT_ROOT/scripts/helpers/preflight.sh"
PREFLIGHT_STUB_BIN="$TEST_TMP_DIR/preflight-stub-bin"
PREFLIGHT_CLEAN_BIN="$TEST_TMP_DIR/preflight-clean-bin"
mkdir -p "$PREFLIGHT_STUB_BIN" "$PREFLIGHT_CLEAN_BIN"
cat > "$PREFLIGHT_STUB_BIN/codex" <<'STUB'
#!/usr/bin/env bash
printf 'codex-cli 99.0.0\n'
STUB
chmod +x "$PREFLIGHT_STUB_BIN/codex"
cp "$PREFLIGHT_STUB_BIN/codex" "$PREFLIGHT_CLEAN_BIN/codex"
for _tool in bash sh dirname basename sed awk grep head tail tr cat date jq python3 xargs wc cut sort uniq mktemp rm mkdir timeout gtimeout uname env git; do
    _tool_path="$(command -v "$_tool" 2>/dev/null || true)"
    if [[ -n "$_tool_path" && -x "$_tool_path" ]]; then
        case "$_tool_path" in
            /*) ;;
            *) _tool_path="$(CDPATH='' cd -- "$(dirname -- "$_tool_path")" && pwd)/${_tool_path##*/}" ;;
        esac
        ln -sf "$_tool_path" "$PREFLIGHT_CLEAN_BIN/$_tool"
    fi
done

# Helper: assert that the captured JSON has a top-level key. Uses pure grep on
# the rendered JSON to avoid relying on jq or multi-line python -c invocations
# (the latter trip on Windows python wrappers).
_has_key() {
    local out="$1" key="$2"
    # grep -c (not -q) — -q exits on first match, closing the pipe before
    # echo finishes writing, which under this script's inherited
    # `set -o pipefail` (from test-framework.sh) can fail the whole
    # pipeline on a SIGPIPE write error even though the key was found.
    echo "$out" | grep -cE "\"${key}\"[[:space:]]*:" >/dev/null
}

run_preflight_json() {
    PATH="$PREFLIGHT_STUB_BIN:$PATH" OCTOPUS_PREFLIGHT_PROVIDERS="codex" \
        bash "$PREFLIGHT" --json 2>/dev/null
}

run_preflight_default_json() {
    env -i HOME="$HOME" TMPDIR="$TMPDIR" PATH="$PREFLIGHT_CLEAN_BIN" \
        OCTOPUS_SKIP_PROVIDER_PROBES=true \
        bash "$PREFLIGHT" --json 2>/dev/null
}

test_preflight_exists() {
    test_case "preflight.sh exists"
    [[ -f "$PREFLIGHT" ]] && test_pass || test_fail "preflight.sh not found at $PREFLIGHT"
}

test_json_mode_exits_zero() {
    test_case "--json mode exits 0"
    run_preflight_json >/dev/null
    if [[ $? -eq 0 ]]; then
        test_pass
    else
        test_fail "--json mode exited non-zero"
    fi
}

test_json_mode_emits_valid_json() {
    test_case "--json mode emits parseable JSON"
    local out
    out=$(run_preflight_json)
    if echo "$out" | python3 -c "import json,sys; json.load(sys.stdin)" 2>/dev/null; then
        test_pass
    else
        test_fail "Output is not valid JSON: ${out:0:300}"
    fi
}

test_json_required_keys() {
    test_case "--json output has required top-level keys"
    local out
    out=$(run_preflight_json)
    local missing=""
    for k in providers_ready providers_degraded results versions; do
        _has_key "$out" "$k" || missing="$missing $k"
    done
    if [[ -z "$missing" ]]; then
        test_pass
    else
        test_fail "Missing keys:${missing}"
    fi
}

test_json_versions_has_floor_field() {
    test_case "--json versions sub-object exposes any_below_floor"
    local out
    out=$(run_preflight_json)
    # any_below_floor should appear after "versions"
    if grep -q "any_below_floor" <<< "$out"; then
        test_pass
    else
        test_fail "any_below_floor not found in output"
    fi
}

test_json_results_entries_well_formed() {
    test_case "--json results entries expose the shared readiness schema"
    local panel_out default_out
    panel_out=$(run_preflight_json)
    default_out=$(run_preflight_default_json)
    if echo "$panel_out" | python3 -I -c 'import json,sys; data=json.load(sys.stdin); results=data.get("results", []); required={"provider","status","reason_code","check_kind","checked_at","duration_ms","remediation"}; assert results and all(required <= set(r) for r in results)' 2>/dev/null && \
       echo "$default_out" | python3 -I -c 'import json,sys; data=json.load(sys.stdin); results=data.get("results", []); required={"provider","status","reason_code","check_kind","checked_at","duration_ms","remediation"}; assert len(results) > 1 and all(required <= set(r) for r in results)' 2>/dev/null; then
        test_pass
    else
        test_fail "No well-formed shared readiness entries found (panel/default)"
    fi
}

test_exit_code_mode_returns_zero() {
    test_case "--exit-code mode always exits 0"
    bash "$PREFLIGHT" --exit-code
    if [[ $? -eq 0 ]]; then
        test_pass
    else
        test_fail "--exit-code mode returned non-zero"
    fi
}

test_human_guidance_matches_ready_provider_count() {
    test_case "human guidance distinguishes zero, Claude-only, single, and multi-provider readiness"
    local fixture_root="$TEST_TMP_DIR/preflight-guidance"
    local fixture_script="$fixture_root/helpers/preflight.sh"
    local output failures=""
    mkdir -p "$fixture_root/helpers" "$fixture_root/lib"
    cp "$PREFLIGHT" "$fixture_script"
    cat > "$fixture_root/lib/preflight.sh" <<'STUB'
octo_provider_readiness_all() {
    printf '%s\n' "$PREFLIGHT_FIXTURE_RESULTS"
}
STUB

    output="$(PREFLIGHT_FIXTURE_RESULTS='' bash "$fixture_script" 2>/dev/null)"
    [[ "$output" == *"No provider is ready."* ]] || failures+="zero-ready guidance missing; "

    output="$(PREFLIGHT_FIXTURE_RESULTS='{"provider":"claude","status":"available","reason_code":"ready"}' \
        bash "$fixture_script" 2>/dev/null)"
    [[ "$output" == *"Claude-only mode is available."* ]] || failures+="Claude-only guidance missing; "

    output="$(PREFLIGHT_FIXTURE_RESULTS='{"provider":"codex","status":"available","reason_code":"ready"}' \
        bash "$fixture_script" 2>/dev/null)"
    [[ "$output" == *"One provider is ready: codex."* ]] || failures+="single-provider guidance missing; "

    output="$(PREFLIGHT_FIXTURE_RESULTS=$'{"provider":"claude","status":"available","reason_code":"ready"}\n{"provider":"codex","status":"available","reason_code":"ready"}' \
        bash "$fixture_script" 2>/dev/null)"
    [[ "$output" == *"Multi-provider mode is ready."* ]] || failures+="two-provider guidance missing; "

    if [[ -z "$failures" ]]; then
        test_pass
    else
        test_fail "$failures"
    fi
}

test_missing_jq_reports_clean_error() {
    test_case "missing jq reports a clean installation error"
    local no_jq_bin="$TEST_TMP_DIR/no-jq-bin" no_jq_output no_jq_rc
    mkdir -p "$no_jq_bin"
    ln -s "$(command -v dirname)" "$no_jq_bin/dirname"
    set +e
    no_jq_output="$(PATH="$no_jq_bin" /bin/bash "$PREFLIGHT" --json 2>&1)"
    no_jq_rc=$?
    set -e
    if [[ "$no_jq_rc" -eq 1 ]] &&
       [[ "$no_jq_output" == *"requires jq. Install jq and retry."* ]] &&
       [[ "$no_jq_output" != *"command not found"* ]]; then
        test_pass
    else
        test_fail "missing-jq diagnostic was unclear: rc=$no_jq_rc output=$no_jq_output"
    fi
}

test_preflight_exists
test_json_mode_exits_zero
test_json_mode_emits_valid_json
test_json_required_keys
test_json_versions_has_floor_field
test_json_results_entries_well_formed
test_exit_code_mode_returns_zero
test_human_guidance_matches_ready_provider_count
test_missing_jq_reports_clean_error

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group preflight-json "$group_pid"
set -e

# Check versions
c9_begin_group check-versions
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group check-versions || exit 1
set +uo pipefail
# Smoke tests for scripts/helpers/check-versions.sh
# Validates: file exists, syntax clean, all three output modes, floor comparison logic.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "check-versions.sh"

CHECK_VERSIONS="$PROJECT_ROOT/scripts/helpers/check-versions.sh"
PROVIDER_VERSIONS="$PROJECT_ROOT/scripts/lib/provider-versions.sh"
CHECK_VERSIONS_STUB_BIN="$TEST_TMP_DIR/check-versions-stub-bin"
mkdir -p "$CHECK_VERSIONS_STUB_BIN"
cat > "$CHECK_VERSIONS_STUB_BIN/codex" <<'STUB'
#!/usr/bin/env bash
printf 'codex-cli 99.0.0\n'
STUB
chmod +x "$CHECK_VERSIONS_STUB_BIN/codex"

# ── File existence ─────────────────────────────────────────────────────────

test_file_exists() {
    test_case "check-versions.sh exists"
    if [[ -f "$CHECK_VERSIONS" ]]; then
        test_pass
    else
        test_fail "check-versions.sh not found at $CHECK_VERSIONS"
    fi
}

test_provider_versions_exists() {
    test_case "provider-versions.sh dependency exists"
    if [[ -f "$PROVIDER_VERSIONS" ]]; then
        test_pass
    else
        test_fail "provider-versions.sh not found at $PROVIDER_VERSIONS"
    fi
}

# ── Syntax ─────────────────────────────────────────────────────────────────

test_syntax_clean() {
    test_case "check-versions.sh has valid bash syntax"
    if bash -n "$CHECK_VERSIONS" 2>/dev/null; then
        test_pass
    else
        test_fail "bash -n reported syntax errors"
    fi
}

test_provider_versions_syntax_clean() {
    test_case "provider-versions.sh has valid bash syntax"
    if bash -n "$PROVIDER_VERSIONS" 2>/dev/null; then
        test_pass
    else
        test_fail "bash -n reported syntax errors in provider-versions.sh"
    fi
}

# ── Mode: interactive (default) ────────────────────────────────────────────

test_default_mode_runs() {
    test_case "default mode exits 0 and produces output"
    local installed_out="" installed_rc=0 empty_out="" empty_rc=0
    installed_out=$(OCTO_ROOT="$PROJECT_ROOT" OCTO_CODEX_MIN_VERSION="1.0.0" PATH="$CHECK_VERSIONS_STUB_BIN:$PATH" \
        OCTOPUS_PREFLIGHT_DIAGNOSTIC_PROVIDERS="codex" bash "$CHECK_VERSIONS" 2>/dev/null) || installed_rc=$?
    empty_out=$(OCTO_ROOT="$PROJECT_ROOT" OCTO_CODEX_MIN_VERSION="1.0.0" \
        OCTOPUS_PREFLIGHT_DIAGNOSTIC_PROVIDERS="nonexistent-provider" bash "$CHECK_VERSIONS" 2>/dev/null) || empty_rc=$?
    if [[ $installed_rc -ne 0 || $empty_rc -ne 0 ]]; then
        test_fail "Unexpected exit codes (installed=$installed_rc, empty=$empty_rc)"
        return 0
    fi
    if grep -qE 'codex v99\.0\.0' <<< "$installed_out" && grep -q "no provider CLIs detected" <<< "$empty_out"; then
        test_pass
    else
        test_fail "Unexpected check-versions output: installed=${installed_out:0:120} empty=${empty_out:0:120}"
    fi
}

# ── Mode: --exit-code ──────────────────────────────────────────────────────

test_exit_code_mode_exits_0_when_all_ok() {
    test_case "--exit-code mode produces no output and exits 0 or 1"
    local installed_out="" installed_rc=0 empty_out="" empty_rc=0
    installed_out=$(OCTO_ROOT="$PROJECT_ROOT" OCTO_CODEX_MIN_VERSION="1.0.0" PATH="$CHECK_VERSIONS_STUB_BIN:$PATH" \
        OCTOPUS_PREFLIGHT_DIAGNOSTIC_PROVIDERS="codex" bash "$CHECK_VERSIONS" --exit-code 2>/dev/null) || installed_rc=$?
    empty_out=$(OCTO_ROOT="$PROJECT_ROOT" OCTO_CODEX_MIN_VERSION="1.0.0" \
        OCTOPUS_PREFLIGHT_DIAGNOSTIC_PROVIDERS="nonexistent-provider" bash "$CHECK_VERSIONS" --exit-code 2>/dev/null) || empty_rc=$?
    if [[ $installed_rc -eq 0 && $empty_rc -eq 0 && -z "$installed_out" && -z "$empty_out" ]]; then
        test_pass
    else
        test_fail "Unexpected --exit-code result (installed=$installed_rc/$installed_out, empty=$empty_rc/$empty_out)"
    fi
}

# ── Mode: --json ───────────────────────────────────────────────────────────

test_json_mode_valid_json_structure() {
    test_case "--json mode outputs valid JSON with required keys"
    local installed_out="" installed_rc=0 empty_out="" empty_rc=0
    installed_out=$(OCTO_ROOT="$PROJECT_ROOT" OCTO_CODEX_MIN_VERSION="1.0.0" PATH="$CHECK_VERSIONS_STUB_BIN:$PATH" \
        OCTOPUS_PREFLIGHT_DIAGNOSTIC_PROVIDERS="codex" bash "$CHECK_VERSIONS" --json 2>/dev/null) || installed_rc=$?
    empty_out=$(OCTO_ROOT="$PROJECT_ROOT" OCTO_CODEX_MIN_VERSION="1.0.0" \
        OCTOPUS_PREFLIGHT_DIAGNOSTIC_PROVIDERS="nonexistent-provider" bash "$CHECK_VERSIONS" --json 2>/dev/null) || empty_rc=$?
    if [[ $installed_rc -eq 0 && $empty_rc -eq 0 ]] && \
       printf '%s' "$installed_out" | python3 -I -S -c '
import json, sys
data = json.load(sys.stdin)
assert data.get("any_below_floor") is False, data
results = data.get("results")
assert isinstance(results, list) and any(r.get("name") == "codex v99.0.0" and r.get("status") == "ok" for r in results), data
' 2>/dev/null && \
       printf '%s' "$empty_out" | python3 -I -S -c '
import json, sys
data = json.load(sys.stdin)
assert data.get("any_below_floor") is False and data.get("results") == [], data
' 2>/dev/null; then
        test_pass
    else
        test_fail "JSON missing expected keys or structure (installed_rc=$installed_rc empty_rc=$empty_rc): installed=${installed_out:0:120} empty=${empty_out:0:120}"
    fi
}

test_json_mode_no_stderr_errors() {
    test_case "--json mode produces no errors on stderr"
    local installed_err="" empty_err="" installed_rc=0 empty_rc=0
    installed_err=$(OCTO_ROOT="$PROJECT_ROOT" OCTO_CODEX_MIN_VERSION="1.0.0" PATH="$CHECK_VERSIONS_STUB_BIN:$PATH" \
        OCTOPUS_PREFLIGHT_DIAGNOSTIC_PROVIDERS="codex" bash "$CHECK_VERSIONS" --json 2>&1 >/dev/null) || installed_rc=$?
    empty_err=$(OCTO_ROOT="$PROJECT_ROOT" OCTO_CODEX_MIN_VERSION="1.0.0" \
        OCTOPUS_PREFLIGHT_DIAGNOSTIC_PROVIDERS="nonexistent-provider" bash "$CHECK_VERSIONS" --json 2>&1 >/dev/null) || empty_rc=$?
    if [[ $installed_rc -eq 0 && $empty_rc -eq 0 && -z "$installed_err" && -z "$empty_err" ]]; then
        test_pass
    else
        test_fail "Unexpected stderr or exit status (installed=$installed_rc:'$installed_err' empty=$empty_rc:'$empty_err')"
    fi
}

# ── Floor logic via octo_version_ok() ─────────────────────────────────────

test_version_ok_equal() {
    test_case "octo_version_ok: equal versions pass"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    if octo_version_ok "1.0.0" "1.0.0"; then
        test_pass
    else
        test_fail "1.0.0 >= 1.0.0 should pass"
    fi
}

test_version_ok_newer() {
    test_case "octo_version_ok: newer installed version passes"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    if octo_version_ok "2.5.3" "1.0.0"; then
        test_pass
    else
        test_fail "2.5.3 >= 1.0.0 should pass"
    fi
}

test_version_ok_older_fails() {
    test_case "octo_version_ok: older version fails (returns 1)"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    if ! octo_version_ok "0.9.9" "1.0.0"; then
        test_pass
    else
        test_fail "0.9.9 < 1.0.0 should fail"
    fi
}

test_version_ok_unknown_passes() {
    test_case "octo_version_ok: unknown version fails open (returns 0)"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    if octo_version_ok "unknown" "1.0.0"; then
        test_pass
    else
        test_fail "unknown should fail open (return 0)"
    fi
}

test_version_ok_patch_newer() {
    test_case "octo_version_ok: patch increment passes"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    if octo_version_ok "0.100.1" "0.100.0"; then
        test_pass
    else
        test_fail "0.100.1 >= 0.100.0 should pass"
    fi
}

test_version_ok_09_not_octal() {
    test_case "octo_version_ok: versions with 08/09 components don't hit octal error"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    if octo_version_ok "9.10.0" "9.09.0"; then
        test_pass
    else
        test_fail "9.10.0 >= 9.09.0 should pass (base-10 arithmetic)"
    fi
}

# ── Floor constants defined ────────────────────────────────────────────────

test_floor_constants_defined() {
    test_case "All floor constants are non-empty"
    if (
        unset OCTO_CODEX_MIN_VERSION OCTO_AGY_MIN_VERSION OCTO_QWEN_MIN_VERSION \
            OCTO_GH_MIN_VERSION OCTO_OPENCODE_MIN_VERSION
        # shellcheck source=/dev/null
        source "$PROVIDER_VERSIONS"
        failed=0
        for var in OCTO_CODEX_MIN_VERSION OCTO_AGY_MIN_VERSION OCTO_QWEN_MIN_VERSION \
            OCTO_GH_MIN_VERSION OCTO_OPENCODE_MIN_VERSION; do
            if [[ -z "${!var:-}" ]]; then
                echo "  Missing: $var"
                failed=1
            fi
        done
        exit "$failed"
    ); then
        test_pass
    else
        test_fail "One or more floor constants are empty or undefined"
    fi
}

# Run all tests
test_file_exists
test_provider_versions_exists
test_syntax_clean
test_provider_versions_syntax_clean
test_default_mode_runs
test_exit_code_mode_exits_0_when_all_ok
test_json_mode_valid_json_structure
test_json_mode_no_stderr_errors
test_version_ok_equal
test_version_ok_newer
test_version_ok_older_fails
test_version_ok_unknown_passes
test_version_ok_patch_newer
test_version_ok_09_not_octal
test_floor_constants_defined

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group check-versions "$group_pid"
set -e

# Detect providers
c9_begin_group detect-providers
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group detect-providers || exit 1
set +uo pipefail
# Tests provider detection logic

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
source "$SCRIPT_DIR/../helpers/mock-helpers.sh"

test_suite "Provider Detection"

_build_provider_fixture_env() {
    local name="$1"
    shift
    local bin_dir="$TEST_TMP_DIR/detect-bin-$name"
    local home_dir="$TEST_TMP_DIR/detect-home-$name"
    mkdir -p "$bin_dir" "$home_dir/.codex"
    python3 -I -S - "$bin_dir" <<'PY_CLEAN_PATH'
import os, sys
exclude = {
    "codex", "agy", "antigravity", "gemini", "claude", "opencode",
    "copilot", "ollama", "qwen", "kimi", "perplexity", "vibe", "grok",
    "agent",
}
dst = sys.argv[1]
seen = set()
for d in os.environ.get("PATH", "").split(":"):
    if not d or not os.path.isdir(d):
        continue
    abs_d = os.path.abspath(d)
    try:
        names = os.listdir(abs_d)
    except OSError:
        continue
    for item in names:
        if item in exclude or item in seen:
            continue
        full = os.path.join(abs_d, item)
        if os.path.isfile(full) and os.access(full, os.X_OK):
            seen.add(item)
            try:
                os.symlink(full, os.path.join(dst, item))
            except FileExistsError:
                pass
PY_CLEAN_PATH
    local provider
    for provider in "$@"; do
        case "$provider" in
            codex)
                printf '%s\n' '#!/usr/bin/env bash' 'printf "codex-cli 99.0.0\n"' > "$bin_dir/codex"
                chmod +x "$bin_dir/codex"
                printf '{"tokens":{"access_token":"fixture-token"}}\n' > "$home_dir/.codex/auth.json"
                ;;
            agy)
                printf '%s\n' '#!/usr/bin/env bash' 'printf "antigravity 1.0.0\n"' > "$bin_dir/agy"
                chmod +x "$bin_dir/agy"
                ;;
        esac
    done
}

test_detect_both_providers() {
    test_case "Detects both Codex and Antigravity when available"

    _build_provider_fixture_env both codex agy
    local bin_dir="$TEST_TMP_DIR/detect-bin-both"
    local home_dir="$TEST_TMP_DIR/detect-home-both"
    local status_out="" probe_out="" status_rc=0 probe_rc=0
    status_out=$(env -i HOME="$home_dir" TMPDIR="$TMPDIR" PATH="$bin_dir" \
        OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" OCTOPUS_SKIP_PROVIDER_PROBES=true \
        bash "$PROJECT_ROOT/scripts/orchestrate.sh" status 2>&1) || status_rc=$?
    probe_out=$(env -i HOME="$home_dir" TMPDIR="$TMPDIR" PATH="$bin_dir" \
        OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" OCTOPUS_SKIP_PROVIDER_PROBES=true \
        bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1) || probe_rc=$?

    if [[ $status_rc -eq 0 && $probe_rc -eq 0 ]] && \
       grep -qE 'Codex/OpenAI:.*✓' <<< "$status_out" && \
       grep -qE 'Antigravity:.*✓' <<< "$status_out"; then
        test_pass
    else
        test_fail "Both-provider detection failed (status_rc=$status_rc probe_rc=$probe_rc): ${status_out:0:400} ${probe_out:0:200}"
        return 1
    fi
}

test_detect_single_provider() {
    test_case "Works with single provider available"

    _build_provider_fixture_env single codex
    local bin_dir="$TEST_TMP_DIR/detect-bin-single"
    local home_dir="$TEST_TMP_DIR/detect-home-single"
    local status_out="" probe_out="" status_rc=0 probe_rc=0
    status_out=$(env -i HOME="$home_dir" TMPDIR="$TMPDIR" PATH="$bin_dir" \
        OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" OCTOPUS_SKIP_PROVIDER_PROBES=true \
        bash "$PROJECT_ROOT/scripts/orchestrate.sh" status 2>&1) || status_rc=$?
    probe_out=$(env -i HOME="$home_dir" TMPDIR="$TMPDIR" PATH="$bin_dir" \
        OCTOPUS_PROJECT_DIR="$PROJECT_ROOT" OCTOPUS_SKIP_PROVIDER_PROBES=true \
        bash "$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1) || probe_rc=$?

    if [[ $status_rc -eq 0 && $probe_rc -eq 0 ]] && \
       grep -qE 'Codex/OpenAI:.*✓' <<< "$status_out" && \
       grep -qE 'Antigravity:.*✗' <<< "$status_out"; then
        test_pass
    else
        test_fail "Single-provider detection failed (status_rc=$status_rc probe_rc=$probe_rc): ${status_out:0:400} ${probe_out:0:200}"
        return 1
    fi
}

test_provider_version_check() {
    test_case "Provider commands are callable"

    # Check if real providers exist
    local has_codex=false
    local has_agy=false

    if command -v codex &>/dev/null; then
        has_codex=true
    fi

    if command -v agy &>/dev/null; then
        has_agy=true
    fi

    if [[ "$has_codex" == "true" ]] || [[ "$has_agy" == "true" ]]; then
        test_pass
    else
        test_skip "No real providers installed"
        return 0
    fi
}

# Run tests
test_detect_both_providers
test_detect_single_provider
test_provider_version_check

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group detect-providers "$group_pid"
set -e

# Ollama models
c9_begin_group ollama-models
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group ollama-models || exit 1
set +uo pipefail
# Smoke tests for scripts/helpers/check-ollama-models.sh
# Uses OCTO_OLLAMA_API_URL=file:///tmp/... to mock the Ollama API.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "check-ollama-models.sh"

set -e

CHECK_SCRIPT="$PROJECT_ROOT/scripts/helpers/check-ollama-models.sh"
PROVIDER_VERSIONS="$PROJECT_ROOT/scripts/lib/provider-versions.sh"
export OCTO_OLLAMA_STALE_DAYS=30

mkdir -p "$TEST_TMP_DIR" "$TEST_TMP_DIR/offline-curl-bin"
cat > "$TEST_TMP_DIR/offline-curl-bin/curl" <<'STUB'
#!/usr/bin/env bash
exit 7
STUB
chmod +x "$TEST_TMP_DIR/offline-curl-bin/curl"

# Build a fixture with 1 fresh model, 1 stale model
build_mixed_fixture() {
    python3 - "$1" <<'PYEOF'
import sys, json, datetime
now = datetime.datetime.now(datetime.timezone.utc)
fresh = now.strftime('%Y-%m-%dT%H:%M:%S.000Z')
stale = (now - datetime.timedelta(days=45)).strftime('%Y-%m-%dT%H:%M:%S.000Z')
data = {"models": [
    {"name": "fresh-model:latest", "modified_at": fresh},
    {"name": "stale-model:latest", "modified_at": stale},
]}
with open(sys.argv[1], "w") as f:
    json.dump(data, f)
PYEOF
}

build_all_fresh_fixture() {
    python3 - "$1" <<'PYEOF'
import sys, json, datetime
now = datetime.datetime.now(datetime.timezone.utc)
fresh = now.strftime('%Y-%m-%dT%H:%M:%S.000Z')
data = {"models": [
    {"name": "model-a:latest", "modified_at": fresh},
    {"name": "model-b:latest", "modified_at": fresh},
]}
with open(sys.argv[1], "w") as f:
    json.dump(data, f)
PYEOF
}

build_empty_fixture() {
    echo '{"models": []}' > "$1"
}

# ── File existence ─────────────────────────────────────────────────────────

test_file_exists() {
    test_case "check-ollama-models.sh exists"
    [[ -f "$CHECK_SCRIPT" ]] && test_pass || test_fail "Script not found at $CHECK_SCRIPT"
}

test_provider_versions_has_helper() {
    test_case "provider-versions.sh defines octo_ollama_model_age_ok"
    if grep -q "octo_ollama_model_age_ok()" "$PROVIDER_VERSIONS"; then
        test_pass
    else
        test_fail "octo_ollama_model_age_ok not found in provider-versions.sh"
    fi
}

# ── Syntax ─────────────────────────────────────────────────────────────────

test_syntax_clean() {
    test_case "check-ollama-models.sh syntax is valid"
    bash -n "$CHECK_SCRIPT" 2>/dev/null && test_pass || test_fail "Bash syntax error"
}

# ── Mixed fresh + stale ────────────────────────────────────────────────────

test_mixed_human_output() {
    test_case "Mixed fixture: human output lists both models"
    local fixture="$TEST_TMP_DIR/mixed.json"
    build_mixed_fixture "$fixture"
    local out
    out=$(OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" 2>&1 || true)
    if grep -q "fresh-model" <<< "$out" && grep -q "stale-model" <<< "$out"; then
        test_pass
    else
        test_fail "Expected both models in output. Got: $out"
    fi
}

test_mixed_count_stale_returns_one() {
    test_case "Mixed fixture: --count-stale returns 1"
    local fixture="$TEST_TMP_DIR/mixed.json"
    build_mixed_fixture "$fixture"
    local count
    count=$(OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --count-stale 2>/dev/null)
    [[ "$count" == "1" ]] && test_pass || test_fail "Expected 1, got '$count'"
}

test_mixed_exit_code_is_one() {
    test_case "Mixed fixture: --exit-code returns 1"
    local fixture="$TEST_TMP_DIR/mixed.json"
    build_mixed_fixture "$fixture"
    set +e
    OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --exit-code 2>/dev/null
    local rc=$?
    set -e
    [[ "$rc" -eq 1 ]] && test_pass || test_fail "Expected exit 1, got $rc"
}

test_mixed_json_valid() {
    test_case "Mixed fixture: --json produces valid JSON"
    local fixture="$TEST_TMP_DIR/mixed.json"
    build_mixed_fixture "$fixture"
    local out
    out=$(OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --json 2>/dev/null)
    if echo "$out" | python3 -m json.tool >/dev/null 2>&1; then
        test_pass
    else
        test_fail "Invalid JSON: $out"
    fi
}

test_mixed_json_has_stale_field() {
    test_case "Mixed fixture: --json includes stale=1"
    local fixture="$TEST_TMP_DIR/mixed.json"
    build_mixed_fixture "$fixture"
    local stale_val
    stale_val=$(OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --json 2>/dev/null \
        | python3 -c "import json,sys; print(json.load(sys.stdin)['stale'])" 2>/dev/null)
    [[ "$stale_val" == "1" ]] && test_pass || test_fail "Expected stale=1, got '$stale_val'"
}

# ── All fresh ──────────────────────────────────────────────────────────────

test_all_fresh_count_zero() {
    test_case "All-fresh fixture: --count-stale returns 0"
    local fixture="$TEST_TMP_DIR/all-fresh.json"
    build_all_fresh_fixture "$fixture"
    local count
    count=$(OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --count-stale 2>/dev/null)
    [[ "$count" == "0" ]] && test_pass || test_fail "Expected 0, got '$count'"
}

test_all_fresh_exit_zero() {
    test_case "All-fresh fixture: --exit-code returns 0"
    local fixture="$TEST_TMP_DIR/all-fresh.json"
    build_all_fresh_fixture "$fixture"
    OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --exit-code 2>/dev/null
    local rc=$?
    [[ "$rc" -eq 0 ]] && test_pass || test_fail "Expected exit 0, got $rc"
}

# ── Empty / unreachable ────────────────────────────────────────────────────

test_empty_fixture_count_zero() {
    test_case "Empty models array: --count-stale returns 0"
    local fixture="$TEST_TMP_DIR/empty.json"
    build_empty_fixture "$fixture"
    local count
    count=$(OCTO_OLLAMA_API_URL="file://$fixture" bash "$CHECK_SCRIPT" --count-stale 2>/dev/null)
    [[ "$count" == "0" ]] && test_pass || test_fail "Expected 0, got '$count'"
}

test_unreachable_server_exit_zero() {
    test_case "Unreachable server: exits 0 (fail open)"
    PATH="$TEST_TMP_DIR/offline-curl-bin:$PATH" OCTO_OLLAMA_API_URL="http://localhost:65530" bash "$CHECK_SCRIPT" --exit-code 2>/dev/null
    local rc=$?
    [[ "$rc" -eq 0 ]] && test_pass || test_fail "Expected exit 0, got $rc"
}

test_unreachable_count_stale_zero() {
    test_case "Unreachable server: --count-stale returns 0"
    local count
    count=$(PATH="$TEST_TMP_DIR/offline-curl-bin:$PATH" OCTO_OLLAMA_API_URL="http://localhost:65530" bash "$CHECK_SCRIPT" --count-stale 2>/dev/null)
    [[ "$count" == "0" ]] && test_pass || test_fail "Expected 0, got '$count'"
}

# ── Comparator unit tests ──────────────────────────────────────────────────

test_age_ok_unknown_date_passes() {
    test_case "octo_ollama_model_age_ok fails open on empty input"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    octo_ollama_model_age_ok "" && test_pass || test_fail "Should fail open on empty"
}

test_age_ok_garbage_date_passes() {
    test_case "octo_ollama_model_age_ok fails open on garbage input"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    octo_ollama_model_age_ok "not-a-date" && test_pass || test_fail "Should fail open on garbage"
}

test_age_ok_fresh_passes() {
    test_case "octo_ollama_model_age_ok passes for fresh model"
    # shellcheck source=/dev/null
    source "$PROVIDER_VERSIONS"
    local fresh
    fresh=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    octo_ollama_model_age_ok "$fresh" && test_pass || test_fail "Fresh model should pass"
}

# ── Run all tests ──────────────────────────────────────────────────────────

test_file_exists
test_provider_versions_has_helper
test_syntax_clean
test_mixed_human_output
test_mixed_count_stale_returns_one
test_mixed_exit_code_is_one
test_mixed_json_valid
test_mixed_json_has_stale_field
test_all_fresh_count_zero
test_all_fresh_exit_zero
test_empty_fixture_count_zero
test_unreachable_server_exit_zero
test_unreachable_count_stale_zero
test_age_ok_unknown_date_passes
test_age_ok_garbage_date_passes
test_age_ok_fresh_passes

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group ollama-models "$group_pid"
set -e

(( group_failures == 0 ))
