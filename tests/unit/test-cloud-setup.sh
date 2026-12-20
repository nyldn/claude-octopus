#!/usr/bin/env bash
# Unit tests for scripts/cloud-setup.sh, docs/CLOUD-SETUP.md, and README.md link.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd -P)"
CLOUD_SETUP="${PROJECT_ROOT}/scripts/cloud-setup.sh"
CLOUD_DOC="${PROJECT_ROOT}/docs/CLOUD-SETUP.md"
README_FILE="${PROJECT_ROOT}/README.md"

# shellcheck source=../helpers/test-framework.sh
source "${PROJECT_ROOT}/tests/helpers/test-framework.sh"

HOST_BASH="$(command -v bash)"
HOST_NODE="$(command -v node 2>/dev/null || true)"
HOST_SHELLCHECK="$(command -v shellcheck 2>/dev/null || true)"

# Build an isolated bin directory containing ONLY bash (no npm, codex, gemini, rtk, node, jq, curl)
make_empty_bin_dir() {
    local dir="$1"
    rm -rf "$dir"
    mkdir -p "$dir"
    ln -sf "$HOST_BASH" "$dir/bash"
}

make_stub_exe() {
    local dir="$1"
    local name="$2"
    local body="$3"
    cat > "${dir}/${name}" <<EOF
#!/usr/bin/env bash
${body}
EOF
    chmod +x "${dir}/${name}"
}

test_suite "Cloud Environment Setup Script & Documentation"

# 1. File existence, executable bit, and bash -n syntax check
test_case "scripts/cloud-setup.sh exists, is executable, and passes bash -n"
if assert_file_exists "$CLOUD_SETUP" "scripts/cloud-setup.sh must exist" &&
   assert_true "[[ -x \"$CLOUD_SETUP\" ]]" "scripts/cloud-setup.sh must be executable" &&
   assert_true "\"$HOST_BASH\" -n \"$CLOUD_SETUP\"" "bash -n must pass"; then
    test_pass
fi

# 2. shellcheck -S warning passes with 0 warnings
test_case "scripts/cloud-setup.sh passes shellcheck -S warning"
if [[ -z "$HOST_SHELLCHECK" ]]; then
    test_skip "shellcheck not installed on host"
else
    sc_out=""
    sc_rc=0
    sc_out="$("$HOST_SHELLCHECK" -S warning "$CLOUD_SETUP" 2>&1)" || sc_rc=$?
    if assert_exit_code 0 "$sc_rc" "shellcheck -S warning failed: $sc_out"; then
        test_pass
    fi
fi

# 3. --help and -h show usage and required env vars
test_case "--help and -h print usage and required env vars"
help_out=""
help_rc=0
help_out="$(env -i PATH="$TEST_TMP_DIR/empty" "$HOST_BASH" "$CLOUD_SETUP" --help 2>&1)" || help_rc=$?
short_out=""
short_rc=0
short_out="$(env -i PATH="$TEST_TMP_DIR/empty" "$HOST_BASH" "$CLOUD_SETUP" -h 2>&1)" || short_rc=$?
if assert_exit_code 0 "$help_rc" "--help should exit 0" &&
   assert_exit_code 0 "$short_rc" "-h should exit 0" &&
   assert_contains "$help_out" "--check" "--help lists --check" &&
   assert_contains "$help_out" "--dry-run" "--help lists --dry-run" &&
   assert_contains "$help_out" "--with-rtk" "--help lists --with-rtk" &&
   assert_contains "$help_out" "--json" "--help lists --json" &&
   assert_contains "$help_out" "OPENAI_API_KEY" "--help documents OPENAI_API_KEY" &&
   assert_contains "$help_out" "GEMINI_API_KEY" "--help documents GEMINI_API_KEY" &&
   assert_contains "$help_out" "PERPLEXITY_API_KEY" "--help documents PERPLEXITY_API_KEY" &&
   assert_contains "$help_out" "OPENROUTER_API_KEY" "--help documents OPENROUTER_API_KEY" &&
   assert_contains "$help_out" "Full internet" "--help documents Full internet" &&
   assert_equals "$help_out" "$short_out" "-h and --help should match"; then
    test_pass
fi

# 4. --check is strictly read-only with zero side effects
test_case "--check inspects CLIs and env vars with zero side effects"
check_bin="${TEST_TMP_DIR}/check-bin"
make_empty_bin_dir "$check_bin"
touch_log="${TEST_TMP_DIR}/check-side-effects.log"
rm -f "$touch_log"
make_stub_exe "$check_bin" "codex" "exit 0"
make_stub_exe "$check_bin" "node" "exit 0"
make_stub_exe "$check_bin" "npm" "echo npm_called >> \"$touch_log\"; exit 0"
make_stub_exe "$check_bin" "curl" "echo curl_called >> \"$touch_log\"; exit 0"

check_out=""
check_rc=0
check_out="$(env -i PATH="$check_bin" OPENAI_API_KEY="dummy-openai" "$HOST_BASH" "$CLOUD_SETUP" --check 2>&1)" || check_rc=$?
if assert_exit_code 0 "$check_rc" "--check should exit 0" &&
   assert_file_not_exists "$touch_log" "--check must not invoke npm or curl" &&
   assert_contains "$check_out" "codex:" "--check reports codex" &&
   assert_contains "$check_out" "gemini:" "--check reports gemini" &&
   assert_contains "$check_out" "rtk:" "--check reports rtk" &&
   assert_contains "$check_out" "node:" "--check reports node" &&
   assert_contains "$check_out" "npm:" "--check reports npm" &&
   assert_contains "$check_out" "OPENAI_API_KEY:" "--check reports OPENAI_API_KEY" &&
   assert_contains "$check_out" "GEMINI_API_KEY:" "--check reports GEMINI_API_KEY" &&
   assert_not_contains "$check_out" "dummy-openai" "--check must never print secret value"; then
    test_pass
fi

# 5. --dry-run is strictly read-only even with --with-rtk
test_case "--dry-run reports planned actions with zero side effects"
dry_bin="${TEST_TMP_DIR}/dry-bin"
make_empty_bin_dir "$dry_bin"
dry_log="${TEST_TMP_DIR}/dry-side-effects.log"
rm -f "$dry_log"
make_stub_exe "$dry_bin" "npm" "echo npm_called >> \"$dry_log\"; exit 0"
make_stub_exe "$dry_bin" "curl" "echo curl_called >> \"$dry_log\"; exit 0"

dry_out=""
dry_rc=0
dry_out="$(env -i PATH="$dry_bin" "$HOST_BASH" "$CLOUD_SETUP" --dry-run --with-rtk 2>&1)" || dry_rc=$?
if assert_exit_code 0 "$dry_rc" "--dry-run should exit 0" &&
   assert_file_not_exists "$dry_log" "--dry-run --with-rtk must not invoke npm or curl" &&
   assert_contains "$dry_out" "Planned actions" "--dry-run prints planned actions" &&
   assert_contains "$dry_out" "@openai/codex" "--dry-run mentions @openai/codex" &&
   assert_contains "$dry_out" "@google/gemini-cli" "--dry-run mentions @google/gemini-cli" &&
   assert_contains "$dry_out" "Install RTK" "--dry-run --with-rtk mentions RTK"; then
    test_pass
fi

# 6. --json produces valid machine-readable JSON without jq on PATH
test_case "--check --json and --dry-run --json emit valid JSON without jq"
json_bin="${TEST_TMP_DIR}/json-bin"
make_empty_bin_dir "$json_bin"
make_stub_exe "$json_bin" "codex" "exit 0"
make_stub_exe "$json_bin" "node" "exit 0"
make_stub_exe "$json_bin" "npm" "exit 0"

json_out=""
json_rc=0
json_out="$(env -i PATH="$json_bin" OPENAI_API_KEY="key-1" OPENROUTER_API_KEY="key-2" "$HOST_BASH" "$CLOUD_SETUP" --check --json 2>&1)" || json_rc=$?
dry_json_out=""
dry_json_rc=0
dry_json_out="$(env -i PATH="$json_bin" "$HOST_BASH" "$CLOUD_SETUP" --dry-run --json 2>&1)" || dry_json_rc=$?

json_valid=0
if [[ -n "$HOST_NODE" ]]; then
    "$HOST_NODE" -e '
        const d = JSON.parse(process.argv[1]);
        if (d.schema !== "octopus/cloud-setup-v1") process.exit(1);
        if (d.mode !== "check") process.exit(2);
        if (d.with_rtk !== false) process.exit(3);
        if (d.clis.codex !== "present" || d.clis.gemini !== "missing" || d.clis.rtk !== "missing" || d.clis.node !== "present" || d.clis.npm !== "present") process.exit(4);
        if (d.env.OPENAI_API_KEY !== "set" || d.env.GEMINI_API_KEY !== "unset" || d.env.PERPLEXITY_API_KEY !== "unset" || d.env.OPENROUTER_API_KEY !== "set") process.exit(5);
        if (d.ready_providers.codex !== true || d.ready_providers.gemini !== false || d.ready_providers.openrouter !== true || d.multi_llm_ready !== true) process.exit(6);
        const d2 = JSON.parse(process.argv[2]);
        if (d2.mode !== "dry-run" || d2.multi_llm_ready !== false) process.exit(7);
    ' "$json_out" "$dry_json_out" || json_valid=$?
fi

if assert_exit_code 0 "$json_rc" "--check --json should exit 0" &&
   assert_exit_code 0 "$dry_json_rc" "--dry-run --json should exit 0" &&
   assert_exit_code 0 "$json_valid" "JSON payload validation failed" &&
   assert_not_contains "$json_out" "key-1" "--json must never leak OPENAI_API_KEY" &&
   assert_not_contains "$json_out" "key-2" "--json must never leak OPENROUTER_API_KEY"; then
    test_pass
fi

# 7. Secret non-leakage across all modes (stdout AND stderr)
test_case "secrets never appear in stdout or stderr in any mode"
sec_bin="${TEST_TMP_DIR}/sec-bin"
make_empty_bin_dir "$sec_bin"

sec_openai="sk-secret-do-not-print"
sec_gemini="AIza-secret-do-not-print"
sec_pplx="pplx-secret-do-not-print"
sec_or="sk-or-secret-do-not-print"

sec_check="$(env -i PATH="$sec_bin" \
    OPENAI_API_KEY="$sec_openai" \
    GEMINI_API_KEY="$sec_gemini" \
    PERPLEXITY_API_KEY="$sec_pplx" \
    OPENROUTER_API_KEY="$sec_or" \
    "$HOST_BASH" "$CLOUD_SETUP" --check 2>&1)"
sec_dry="$(env -i PATH="$sec_bin" \
    OPENAI_API_KEY="$sec_openai" \
    GEMINI_API_KEY="$sec_gemini" \
    PERPLEXITY_API_KEY="$sec_pplx" \
    OPENROUTER_API_KEY="$sec_or" \
    "$HOST_BASH" "$CLOUD_SETUP" --dry-run 2>&1)"
sec_json="$(env -i PATH="$sec_bin" \
    OPENAI_API_KEY="$sec_openai" \
    GEMINI_API_KEY="$sec_gemini" \
    PERPLEXITY_API_KEY="$sec_pplx" \
    OPENROUTER_API_KEY="$sec_or" \
    "$HOST_BASH" "$CLOUD_SETUP" --check --json 2>&1)"
sec_setup="$(env -i PATH="$sec_bin" \
    OPENAI_API_KEY="$sec_openai" \
    GEMINI_API_KEY="$sec_gemini" \
    PERPLEXITY_API_KEY="$sec_pplx" \
    OPENROUTER_API_KEY="$sec_or" \
    "$HOST_BASH" "$CLOUD_SETUP" 2>&1)"

all_sec_out="${sec_check}
${sec_dry}
${sec_json}
${sec_setup}"

if assert_not_contains "$all_sec_out" "$sec_openai" "OPENAI_API_KEY secret leaked!" &&
   assert_not_contains "$all_sec_out" "$sec_gemini" "GEMINI_API_KEY secret leaked!" &&
   assert_not_contains "$all_sec_out" "$sec_pplx" "PERPLEXITY_API_KEY secret leaked!" &&
   assert_not_contains "$all_sec_out" "$sec_or" "OPENROUTER_API_KEY secret leaked!" &&
   assert_contains "$sec_check" "set" "--check should report set for configured keys"; then
    test_pass
fi

# 8. Graceful handling when npm, codex, and gemini are absent from PATH
test_case "default setup degrades gracefully when npm, codex, and gemini are absent"
bare_bin="${TEST_TMP_DIR}/bare-bin"
make_empty_bin_dir "$bare_bin"

bare_out=""
bare_rc=0
bare_out="$(env -i PATH="$bare_bin" "$HOST_BASH" "$CLOUD_SETUP" 2>&1)" || bare_rc=$?
if assert_exit_code 0 "$bare_rc" "setup must exit 0 even when npm/codex/gemini are absent" &&
   assert_contains "$bare_out" "npm not found" "setup warns clearly when npm is absent" &&
   assert_contains "$bare_out" "codex:" "setup still prints verification summary" &&
   assert_contains "$bare_out" "missing" "setup reports missing CLIs"; then
    test_pass
fi

# 9. Default setup calls npm for codex & gemini, skips RTK by default, handles npm failure gracefully
test_case "default setup installs codex and gemini via npm, never runs curl without --with-rtk, and survives npm failure"
setup_bin="${TEST_TMP_DIR}/setup-bin"
make_empty_bin_dir "$setup_bin"
npm_log="${TEST_TMP_DIR}/npm-calls.log"
curl_log="${TEST_TMP_DIR}/curl-calls.log"
rm -f "$npm_log" "$curl_log"

make_stub_exe "$setup_bin" "npm" "echo \"\$*\" >> \"$npm_log\"; exit 1"
make_stub_exe "$setup_bin" "curl" "echo \"\$*\" >> \"$curl_log\"; exit 0"

setup_out=""
setup_rc=0
setup_out="$(env -i PATH="$setup_bin" "$HOST_BASH" "$CLOUD_SETUP" 2>&1)" || setup_rc=$?
if assert_exit_code 0 "$setup_rc" "setup must exit 0 even when npm fails offline" &&
   assert_file_exists "$npm_log" "npm should have been invoked" &&
   assert_file_contains "$npm_log" "install -g @openai/codex" "npm should install @openai/codex" &&
   assert_file_contains "$npm_log" "install -g @google/gemini-cli" "npm should install @google/gemini-cli" &&
   assert_file_not_exists "$curl_log" "curl must NEVER run unless --with-rtk is explicitly passed" &&
   assert_contains "$setup_out" "failed to install @openai/codex" "graceful warning on npm failure"; then
    test_pass
fi

# 10. --with-rtk opts into RTK installation
test_case "--with-rtk opts into RTK installation cleanly"
rtk_bin="${TEST_TMP_DIR}/rtk-bin"
make_empty_bin_dir "$rtk_bin"
rtk_curl_log="${TEST_TMP_DIR}/rtk-curl-calls.log"
rm -f "$rtk_curl_log"

make_stub_exe "$rtk_bin" "codex" "exit 0"
make_stub_exe "$rtk_bin" "gemini" "exit 0"
make_stub_exe "$rtk_bin" "curl" "echo \"\$*\" >> \"$rtk_curl_log\"; echo 'true'; exit 0"

rtk_rc=0
env -i PATH="$rtk_bin" "$HOST_BASH" "$CLOUD_SETUP" --with-rtk >/dev/null 2>&1 || rtk_rc=$?
if assert_exit_code 0 "$rtk_rc" "--with-rtk should exit 0" &&
   assert_file_exists "$rtk_curl_log" "--with-rtk should invoke opt-in RTK installer when brew/cargo unavailable"; then
    test_pass
fi

# 11. Unknown flag exits non-zero
test_case "unknown option exits non-zero with helpful error"
bad_rc=0
bad_out="$(env -i PATH="$bare_bin" "$HOST_BASH" "$CLOUD_SETUP" --not-a-real-flag 2>&1)" || bad_rc=$?
if assert_exit_code 2 "$bad_rc" "unknown flag should exit 2" &&
   assert_contains "$bad_out" "unknown option" "error explains unknown option"; then
    test_pass
fi

# 12. docs/CLOUD-SETUP.md covers all required sections and cross-references
test_case "docs/CLOUD-SETUP.md exists and covers required configuration, verification, and audits"
if assert_file_exists "$CLOUD_DOC" "docs/CLOUD-SETUP.md must exist" &&
   assert_file_contains "$CLOUD_DOC" "scripts/cloud-setup.sh" "doc references scripts/cloud-setup.sh" &&
   assert_file_contains "$CLOUD_DOC" "claude.ai/code" "doc references claude.ai/code" &&
   assert_file_contains "$CLOUD_DOC" "OPENAI_API_KEY" "doc documents OPENAI_API_KEY" &&
   assert_file_contains "$CLOUD_DOC" "GEMINI_API_KEY" "doc documents GEMINI_API_KEY" &&
   assert_file_contains "$CLOUD_DOC" "PERPLEXITY_API_KEY" "doc documents PERPLEXITY_API_KEY" &&
   assert_file_contains "$CLOUD_DOC" "OPENROUTER_API_KEY" "doc documents OPENROUTER_API_KEY" &&
   assert_file_contains "$CLOUD_DOC" "Full internet" "doc specifies Full internet network access" &&
   assert_file_contains "$CLOUD_DOC" "bash scripts/cloud-setup.sh --check" "doc shows verification command" &&
   assert_file_contains "$CLOUD_DOC" "/octo:sentinel" "doc cross-references /octo:sentinel" &&
   assert_file_contains "$CLOUD_DOC" "/octo:security" "doc cross-references /octo:security"; then
    test_pass
fi

# 13. README.md links to docs/CLOUD-SETUP.md and respects <= 270 line budget
test_case "README.md links to docs/CLOUD-SETUP.md and stays within <= 270 lines"
readme_lines="$(wc -l < "$README_FILE" | tr -d '[:space:]')"
if assert_file_contains "$README_FILE" "docs/CLOUD-SETUP.md" "README.md must link to docs/CLOUD-SETUP.md" &&
   assert_true "[[ \"$readme_lines\" -le 270 ]]" "README.md must stay <= 270 lines (got $readme_lines)"; then
    test_pass
fi

test_summary
