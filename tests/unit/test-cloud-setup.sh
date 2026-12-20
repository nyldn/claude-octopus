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
HOST_ENV="$(command -v env 2>/dev/null || true)"
HOST_NODE="$(command -v node 2>/dev/null || true)"
HOST_SHELLCHECK="$(command -v shellcheck 2>/dev/null || true)"

# Build an isolated bin directory containing ONLY bash (no npm, codex, agy, gemini, rtk, node, jq, curl, brew, cargo)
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

make_env_capture_stub() {
    local dir="$1"
    local name="$2"
    local log_file="$3"
    local rc="$4"
    {
        printf '#!/usr/bin/env bash\n'
        printf 'LOG_FILE=%q\n' "$log_file"
        printf 'EXIT_RC=%q\n' "$rc"
        cat <<'EOF'
{
  printf 'ARGS=%s\n' "$*"
  printf 'HOME=%s\n' "${HOME-<unset>}"
  printf 'TMPDIR=%s\n' "${TMPDIR-<unset>}"
  printf 'HTTPS_PROXY=%s\n' "${HTTPS_PROXY-<unset>}"
  printf 'npm_config_cache=%s\n' "${npm_config_cache-<unset>}"
  printf 'HOMEBREW_PREFIX=%s\n' "${HOMEBREW_PREFIX-<unset>}"
  printf 'OPENAI_API_KEY=%s\n' "${OPENAI_API_KEY-<unset>}"
  printf 'GEMINI_API_KEY=%s\n' "${GEMINI_API_KEY-<unset>}"
  printf 'GOOGLE_API_KEY=%s\n' "${GOOGLE_API_KEY-<unset>}"
  printf 'GOOGLE_APPLICATION_CREDENTIALS=%s\n' "${GOOGLE_APPLICATION_CREDENTIALS-<unset>}"
  printf 'ANTHROPIC_API_KEY=%s\n' "${ANTHROPIC_API_KEY-<unset>}"
  printf 'ANTHROPIC_AUTH_TOKEN=%s\n' "${ANTHROPIC_AUTH_TOKEN-<unset>}"
  printf 'CLAUDE_CODE_OAUTH_TOKEN=%s\n' "${CLAUDE_CODE_OAUTH_TOKEN-<unset>}"
  printf 'AGY_AUTH_TOKEN=%s\n' "${AGY_AUTH_TOKEN-<unset>}"
  printf 'AWS_SECRET_ACCESS_KEY=%s\n' "${AWS_SECRET_ACCESS_KEY-<unset>}"
  printf 'NPM_TOKEN=%s\n' "${NPM_TOKEN-<unset>}"
  printf 'PERPLEXITY_API_KEY=%s\n' "${PERPLEXITY_API_KEY-<unset>}"
  printf 'OPENROUTER_API_KEY=%s\n' "${OPENROUTER_API_KEY-<unset>}"
  printf 'GITHUB_TOKEN=%s\n' "${GITHUB_TOKEN-<unset>}"
  printf 'GH_TOKEN=%s\n' "${GH_TOKEN-<unset>}"
  printf 'AZURE_CLIENT_SECRET=%s\n' "${AZURE_CLIENT_SECRET-<unset>}"
  printf 'CUSTOM_SECRET_TOKEN=%s\n' "${CUSTOM_SECRET_TOKEN-<unset>}"
} > "$LOG_FILE"
exit "$EXIT_RC"
EOF
    } > "${dir}/${name}"
    chmod +x "${dir}/${name}"
}

json_assert() {
    local payload="$1"
    local expr="$2"
    if [[ -z "$HOST_NODE" ]]; then
        return 0
    fi
    "$HOST_NODE" -e "const d = JSON.parse(process.argv[1]); if (!(${expr})) process.exit(1);" "$payload"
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

# 3. --help and -h show usage, canonical providers, and required env vars
test_case "--help and -h print usage, canonical providers, and required env vars"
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
   assert_contains "$help_out" "PERPLEXITY_API_KEY" "--help documents PERPLEXITY_API_KEY" &&
   assert_contains "$help_out" "OPENROUTER_API_KEY" "--help documents OPENROUTER_API_KEY" &&
   assert_contains "$help_out" "OCTOPUS_CODEX_NPM_SPEC" "--help documents OCTOPUS_CODEX_NPM_SPEC" &&
   assert_contains "$help_out" "agy" "--help documents canonical agy CLI" &&
   assert_contains "$help_out" "cli-session" "--help documents agy cli-session auth" &&
   assert_contains "$help_out" "Full internet" "--help documents Full internet" &&
   assert_not_contains "$help_out" "cargo install rtk" "--help must not mention cargo install rtk" &&
   assert_not_contains "$help_out" "env -u" "--help must not mention env -u denylist" &&
   assert_not_contains "$help_out" "npm install -g @google/gemini-cli" "--help must not recommend installing retired @google/gemini-cli" &&
   assert_equals "$help_out" "$short_out" "-h and --help should match"; then
    test_pass
fi

# 4. --check is strictly read-only with zero side effects
test_case "--check inspects canonical CLIs and env vars with zero side effects"
check_bin="${TEST_TMP_DIR}/check-bin"
make_empty_bin_dir "$check_bin"
touch_log="${TEST_TMP_DIR}/check-side-effects.log"
rm -f "$touch_log"
make_stub_exe "$check_bin" "codex" "exit 0"
make_stub_exe "$check_bin" "node" "exit 0"
make_stub_exe "$check_bin" "npm" "echo npm_called >> \"$touch_log\"; exit 0"
make_stub_exe "$check_bin" "brew" "echo brew_called >> \"$touch_log\"; exit 0"
make_stub_exe "$check_bin" "cargo" "echo cargo_called >> \"$touch_log\"; exit 0"
make_stub_exe "$check_bin" "curl" "echo curl_called >> \"$touch_log\"; exit 0"

check_out=""
check_rc=0
check_out="$(env -i PATH="$check_bin" OPENAI_API_KEY="dummy-openai" "$HOST_BASH" "$CLOUD_SETUP" --check 2>&1)" || check_rc=$?
if assert_exit_code 0 "$check_rc" "--check should exit 0" &&
   assert_file_not_exists "$touch_log" "--check must not invoke npm, brew, cargo, or curl" &&
   assert_contains "$check_out" "codex:" "--check reports codex" &&
   assert_contains "$check_out" "agy:" "--check reports canonical agy" &&
   assert_contains "$check_out" "rtk:" "--check reports rtk" &&
   assert_contains "$check_out" "node:" "--check reports node" &&
   assert_contains "$check_out" "npm:" "--check reports npm" &&
   assert_contains "$check_out" "OPENAI_API_KEY:" "--check reports OPENAI_API_KEY" &&
   assert_contains "$check_out" "PERPLEXITY_API_KEY:" "--check reports PERPLEXITY_API_KEY" &&
   assert_contains "$check_out" "OPENROUTER_API_KEY:" "--check reports OPENROUTER_API_KEY" &&
   assert_not_contains "$check_out" "dummy-openai" "--check must never print secret value"; then
    test_pass
fi

# 5. --dry-run is strictly read-only even with --with-rtk and respects OCTOPUS_CODEX_NPM_SPEC
test_case "--dry-run reports planned actions with zero side effects and honors OCTOPUS_CODEX_NPM_SPEC"
dry_bin="${TEST_TMP_DIR}/dry-bin"
make_empty_bin_dir "$dry_bin"
dry_log="${TEST_TMP_DIR}/dry-side-effects.log"
rm -f "$dry_log"
make_stub_exe "$dry_bin" "npm" "echo npm_called >> \"$dry_log\"; exit 0"
make_stub_exe "$dry_bin" "brew" "echo brew_called >> \"$dry_log\"; exit 0"
make_stub_exe "$dry_bin" "cargo" "echo cargo_called >> \"$dry_log\"; exit 0"

dry_out=""
dry_rc=0
dry_out="$(env -i PATH="$dry_bin" "$HOST_BASH" "$CLOUD_SETUP" --dry-run --with-rtk 2>&1)" || dry_rc=$?
dry_override_out=""
dry_override_rc=0
dry_override_out="$(env -i PATH="$dry_bin" OCTOPUS_CODEX_NPM_SPEC="@openai/codex@0.9.0" "$HOST_BASH" "$CLOUD_SETUP" --dry-run 2>&1)" || dry_override_rc=$?
if assert_exit_code 0 "$dry_rc" "--dry-run should exit 0" &&
   assert_exit_code 0 "$dry_override_rc" "--dry-run with override should exit 0" &&
   assert_file_not_exists "$dry_log" "--dry-run --with-rtk must not invoke npm, brew, or cargo" &&
   assert_contains "$dry_out" "Planned actions" "--dry-run prints planned actions" &&
   assert_contains "$dry_out" "npm install -g --ignore-scripts @openai/codex@0" "--dry-run plans pinned @openai/codex@0 with --ignore-scripts" &&
   assert_not_contains "$dry_out" "npm install -g @google/gemini-cli" "--dry-run must never plan retired @google/gemini-cli install" &&
   assert_not_contains "$dry_out" "cargo install rtk" "--dry-run must never plan cargo install rtk" &&
   assert_contains "$dry_out" "Canonical Gemini CLI (agy)" "--dry-run notes canonical agy CLI" &&
   assert_contains "$dry_out" "Install RTK" "--dry-run --with-rtk mentions RTK" &&
   assert_contains "$dry_override_out" "npm install -g --ignore-scripts @openai/codex@0.9.0" "--dry-run honors OCTOPUS_CODEX_NPM_SPEC with --ignore-scripts"; then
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
        if (d.codex_npm_spec !== "@openai/codex@0") process.exit(4);
        if (d.clis.codex !== "present" || d.clis.agy !== "missing" || d.clis.rtk !== "missing" || d.clis.node !== "present" || d.clis.npm !== "present") process.exit(5);
        if ("gemini" in d.clis) process.exit(6);
        if (d.env.OPENAI_API_KEY !== "set" || d.env.PERPLEXITY_API_KEY !== "unset" || d.env.OPENROUTER_API_KEY !== "set") process.exit(7);
        if (d.ready_providers.codex !== true || d.ready_providers.agy !== false || d.ready_providers.openrouter !== true || d.multi_llm_ready !== true) process.exit(8);
        const d2 = JSON.parse(process.argv[2]);
        if (d2.mode !== "dry-run" || d2.multi_llm_ready !== false) process.exit(9);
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
sec_google="gkey-secret-do-not-print"
sec_anthropic="sk-ant-secret-do-not-print"
sec_pplx="pplx-secret-do-not-print"
sec_or="sk-or-secret-do-not-print"
sec_gh="ghp-secret-do-not-print"
sec_gh2="gho-secret-do-not-print"

sec_check="$(env -i PATH="$sec_bin" \
    OPENAI_API_KEY="$sec_openai" \
    GEMINI_API_KEY="$sec_gemini" \
    GOOGLE_API_KEY="$sec_google" \
    ANTHROPIC_API_KEY="$sec_anthropic" \
    PERPLEXITY_API_KEY="$sec_pplx" \
    OPENROUTER_API_KEY="$sec_or" \
    GITHUB_TOKEN="$sec_gh" \
    GH_TOKEN="$sec_gh2" \
    "$HOST_BASH" "$CLOUD_SETUP" --check 2>&1)"
sec_dry="$(env -i PATH="$sec_bin" \
    OPENAI_API_KEY="$sec_openai" \
    GEMINI_API_KEY="$sec_gemini" \
    GOOGLE_API_KEY="$sec_google" \
    ANTHROPIC_API_KEY="$sec_anthropic" \
    PERPLEXITY_API_KEY="$sec_pplx" \
    OPENROUTER_API_KEY="$sec_or" \
    GITHUB_TOKEN="$sec_gh" \
    GH_TOKEN="$sec_gh2" \
    "$HOST_BASH" "$CLOUD_SETUP" --dry-run 2>&1)"
sec_json="$(env -i PATH="$sec_bin" \
    OPENAI_API_KEY="$sec_openai" \
    GEMINI_API_KEY="$sec_gemini" \
    GOOGLE_API_KEY="$sec_google" \
    ANTHROPIC_API_KEY="$sec_anthropic" \
    PERPLEXITY_API_KEY="$sec_pplx" \
    OPENROUTER_API_KEY="$sec_or" \
    GITHUB_TOKEN="$sec_gh" \
    GH_TOKEN="$sec_gh2" \
    "$HOST_BASH" "$CLOUD_SETUP" --check --json 2>&1)"
sec_setup="$(env -i PATH="$sec_bin" \
    OPENAI_API_KEY="$sec_openai" \
    GEMINI_API_KEY="$sec_gemini" \
    GOOGLE_API_KEY="$sec_google" \
    ANTHROPIC_API_KEY="$sec_anthropic" \
    PERPLEXITY_API_KEY="$sec_pplx" \
    OPENROUTER_API_KEY="$sec_or" \
    GITHUB_TOKEN="$sec_gh" \
    GH_TOKEN="$sec_gh2" \
    "$HOST_BASH" "$CLOUD_SETUP" 2>&1)"

all_sec_out="${sec_check}
${sec_dry}
${sec_json}
${sec_setup}"

if assert_not_contains "$all_sec_out" "$sec_openai" "OPENAI_API_KEY secret leaked!" &&
   assert_not_contains "$all_sec_out" "$sec_gemini" "GEMINI_API_KEY secret leaked!" &&
   assert_not_contains "$all_sec_out" "$sec_google" "GOOGLE_API_KEY secret leaked!" &&
   assert_not_contains "$all_sec_out" "$sec_anthropic" "ANTHROPIC_API_KEY secret leaked!" &&
   assert_not_contains "$all_sec_out" "$sec_pplx" "PERPLEXITY_API_KEY secret leaked!" &&
   assert_not_contains "$all_sec_out" "$sec_or" "OPENROUTER_API_KEY secret leaked!" &&
   assert_not_contains "$all_sec_out" "$sec_gh" "GITHUB_TOKEN secret leaked!" &&
   assert_not_contains "$all_sec_out" "$sec_gh2" "GH_TOKEN secret leaked!" &&
   assert_contains "$sec_check" "set" "--check should report set for configured keys"; then
    test_pass
fi

# 8. Graceful handling when npm, codex, and agy are absent from PATH
test_case "default setup degrades gracefully when npm, codex, and agy are absent"
bare_bin="${TEST_TMP_DIR}/bare-bin"
make_empty_bin_dir "$bare_bin"

bare_out=""
bare_rc=0
bare_out="$(env -i PATH="$bare_bin" "$HOST_BASH" "$CLOUD_SETUP" 2>&1)" || bare_rc=$?
if assert_exit_code 0 "$bare_rc" "setup must exit 0 even when npm/codex/agy are absent" &&
   assert_contains "$bare_out" "npm not found" "setup warns clearly when npm is absent" &&
   assert_contains "$bare_out" "codex:" "setup still prints verification summary" &&
   assert_contains "$bare_out" "agy:" "setup reports canonical agy status" &&
   assert_contains "$bare_out" "missing" "setup reports missing CLIs"; then
    test_pass
fi

# 9. Default setup installs pinned @openai/codex@0 with --ignore-scripts only, supports override, rejects option-like & control-char specs
test_case "default setup passes --ignore-scripts, never installs gemini-cli, rejects invalid/control specs, and survives npm failure"
setup_bin="${TEST_TMP_DIR}/setup-bin"
make_empty_bin_dir "$setup_bin"
npm_log="${TEST_TMP_DIR}/npm-calls.log"
brew_log="${TEST_TMP_DIR}/brew-calls.log"
cargo_log="${TEST_TMP_DIR}/cargo-calls.log"
rm -f "$npm_log" "$brew_log" "$cargo_log"

make_stub_exe "$setup_bin" "npm" "echo \"\$*\" >> \"$npm_log\"; exit 1"
make_stub_exe "$setup_bin" "brew" "echo \"\$*\" >> \"$brew_log\"; exit 0"
make_stub_exe "$setup_bin" "cargo" "echo \"\$*\" >> \"$cargo_log\"; exit 0"

setup_out=""
setup_rc=0
setup_out="$(env -i PATH="$setup_bin" "$HOST_BASH" "$CLOUD_SETUP" 2>&1)" || setup_rc=$?

override_log="${TEST_TMP_DIR}/npm-override.log"
rm -f "$override_log"
make_stub_exe "$setup_bin" "npm" "echo \"\$*\" >> \"$override_log\"; exit 0"
override_rc=0
env -i PATH="$setup_bin" OCTOPUS_CODEX_NPM_SPEC="@openai/codex@0.12.3" "$HOST_BASH" "$CLOUD_SETUP" >/dev/null 2>&1 || override_rc=$?

bad_spec_rc=0
bad_spec_out="$(env -i PATH="$setup_bin" OCTOPUS_CODEX_NPM_SPEC="--registry=https://evil.example" "$HOST_BASH" "$CLOUD_SETUP" --check 2>&1)" || bad_spec_rc=$?

ctrl_npm_log="${TEST_TMP_DIR}/npm-ctrl.log"
rm -f "$ctrl_npm_log"
make_stub_exe "$setup_bin" "npm" "echo \"\$*\" >> \"$ctrl_npm_log\"; exit 0"
ctrl_bs_rc=0
ctrl_bs_out="$(env -i PATH="$setup_bin" OCTOPUS_CODEX_NPM_SPEC=$'example\bfoo' "$HOST_BASH" "$CLOUD_SETUP" --check --json 2>&1)" || ctrl_bs_rc=$?
ctrl_soh_rc=0
ctrl_soh_out="$(env -i PATH="$setup_bin" OCTOPUS_CODEX_NPM_SPEC=$'example\001foo' "$HOST_BASH" "$CLOUD_SETUP" 2>&1)" || ctrl_soh_rc=$?
ctrl_del_rc=0
ctrl_del_out="$(env -i PATH="$setup_bin" OCTOPUS_CODEX_NPM_SPEC=$'example\177foo' "$HOST_BASH" "$CLOUD_SETUP" --dry-run 2>&1)" || ctrl_del_rc=$?
ctrl_nl_rc=0
ctrl_nl_out="$(env -i PATH="$setup_bin" OCTOPUS_CODEX_NPM_SPEC=$'example\nfoo' "$HOST_BASH" "$CLOUD_SETUP" --check 2>&1)" || ctrl_nl_rc=$?

# Verify json_escape handles ALL control characters (< 0x20), backslashes, and quotes cleanly
json_esc_rc=0
if [[ -n "$HOST_NODE" ]]; then
    json_esc_fn="$(sed -n '/^json_escape()/,/^}/p' "$CLOUD_SETUP")"
    escaped_all="$("$HOST_BASH" -c "${json_esc_fn}
json_escape \$'a\"b\\\\c\\bd\\fe\\nf\\rg\\th\\001i\\033j\\037k'" )"
    "$HOST_NODE" -e '
        const parsed = JSON.parse("\"" + process.argv[1] + "\"");
        const expected = "a\"b\\c\bd\fe\nf\rg\th\x01i\x1bj\x1fk";
        if (parsed !== expected) process.exit(1);
    ' "$escaped_all" || json_esc_rc=$?
fi

npm_log_contents="$(cat "$npm_log" 2>/dev/null || true)"
if assert_exit_code 0 "$setup_rc" "setup must exit 0 even when npm fails offline" &&
   assert_exit_code 0 "$override_rc" "setup with OCTOPUS_CODEX_NPM_SPEC override must exit 0" &&
   assert_exit_code 2 "$bad_spec_rc" "option-like OCTOPUS_CODEX_NPM_SPEC must exit 2" &&
   assert_contains "$bad_spec_out" "invalid OCTOPUS_CODEX_NPM_SPEC" "error explains invalid option-like spec" &&
   assert_exit_code 2 "$ctrl_bs_rc" "backspace in OCTOPUS_CODEX_NPM_SPEC must exit 2" &&
   assert_contains "$ctrl_bs_out" "control characters" "error explains rejected backspace spec" &&
   assert_exit_code 2 "$ctrl_soh_rc" "0x01 in OCTOPUS_CODEX_NPM_SPEC must exit 2" &&
   assert_contains "$ctrl_soh_out" "control characters" "error explains rejected 0x01 spec" &&
   assert_exit_code 2 "$ctrl_del_rc" "0x7f in OCTOPUS_CODEX_NPM_SPEC must exit 2" &&
   assert_contains "$ctrl_del_out" "control characters" "error explains rejected 0x7f spec" &&
   assert_exit_code 2 "$ctrl_nl_rc" "newline in OCTOPUS_CODEX_NPM_SPEC must exit 2" &&
   assert_contains "$ctrl_nl_out" "control characters" "error explains rejected newline spec" &&
   assert_file_not_exists "$ctrl_npm_log" "npm must NEVER be invoked when OCTOPUS_CODEX_NPM_SPEC has control characters" &&
   assert_exit_code 0 "$json_esc_rc" "json_escape must emit strictly valid JSON for all control characters (< 0x20), quotes, and backslashes" &&
   assert_file_exists "$npm_log" "npm should have been invoked" &&
   assert_file_contains "$npm_log" "install -g --ignore-scripts @openai/codex@0" "npm should install pinned @openai/codex@0 with --ignore-scripts" &&
   assert_not_contains "$npm_log_contents" "@google/gemini-cli" "npm must NEVER install retired @google/gemini-cli" &&
   assert_file_contains "$override_log" "install -g --ignore-scripts @openai/codex@0.12.3" "npm should honor OCTOPUS_CODEX_NPM_SPEC with --ignore-scripts" &&
   assert_file_not_exists "$brew_log" "brew must NEVER run without --with-rtk" &&
   assert_file_not_exists "$cargo_log" "cargo must NEVER run without --with-rtk" &&
   assert_contains "$setup_out" "failed to install @openai/codex@0" "graceful warning on npm failure"; then
    test_pass
fi

# 10. REGRESSION (a): strict env -i allowlist strips all secrets from npm and brew while preserving allowlisted vars; cargo is NEVER invoked
test_case "installer subprocesses (npm, brew) use strict env -i allowlist, strip all credentials, pass --ignore-scripts, and never invoke cargo"
strip_bin="${TEST_TMP_DIR}/strip-bin"
make_empty_bin_dir "$strip_bin"
if [[ -n "$HOST_ENV" ]]; then
    ln -sf "$HOST_ENV" "$strip_bin/env"
fi

npm_env_log="${TEST_TMP_DIR}/npm-env.log"
brew_env_log="${TEST_TMP_DIR}/brew-env.log"
cargo_env_log="${TEST_TMP_DIR}/cargo-env.log"
rm -f "$npm_env_log" "$brew_env_log" "$cargo_env_log"

# npm succeeds; brew fails so we ALSO prove cargo is NEVER invoked as a fallback.
make_env_capture_stub "$strip_bin" "npm" "$npm_env_log" 0
make_env_capture_stub "$strip_bin" "brew" "$brew_env_log" 1
make_env_capture_stub "$strip_bin" "cargo" "$cargo_env_log" 0

strip_rc=0
env -i \
    PATH="$strip_bin" \
    HOME="/tmp/cloud-test-home" \
    TMPDIR="/tmp/cloud-test-tmp" \
    HTTPS_PROXY="https://proxy.example.test:8080" \
    npm_config_cache="/tmp/cloud-test-npm-cache" \
    HOMEBREW_PREFIX="/opt/homebrew" \
    OPENAI_API_KEY="leak-openai" \
    GEMINI_API_KEY="leak-gemini" \
    GOOGLE_API_KEY="leak-google" \
    GOOGLE_APPLICATION_CREDENTIALS="/tmp/leak-gcp.json" \
    ANTHROPIC_API_KEY="leak-anthropic" \
    ANTHROPIC_AUTH_TOKEN="leak-anthropic-auth" \
    CLAUDE_CODE_OAUTH_TOKEN="leak-claude-oauth" \
    AGY_AUTH_TOKEN="leak-agy-auth" \
    AWS_SECRET_ACCESS_KEY="leak-aws-secret" \
    NPM_TOKEN="leak-npm-token" \
    PERPLEXITY_API_KEY="leak-perplexity" \
    OPENROUTER_API_KEY="leak-openrouter" \
    GITHUB_TOKEN="leak-github" \
    GH_TOKEN="leak-gh" \
    AZURE_CLIENT_SECRET="leak-azure" \
    CUSTOM_SECRET_TOKEN="leak-custom" \
    "$HOST_BASH" "$CLOUD_SETUP" --with-rtk >/dev/null 2>&1 || strip_rc=$?

# Also test path when env is not on PATH (falls back to /usr/bin/env -i)
strip_noenv_bin="${TEST_TMP_DIR}/strip-noenv-bin"
make_empty_bin_dir "$strip_noenv_bin"
npm_noenv_log="${TEST_TMP_DIR}/npm-noenv.log"
rm -f "$npm_noenv_log"
make_env_capture_stub "$strip_noenv_bin" "npm" "$npm_noenv_log" 0
strip_noenv_rc=0
env -i \
    PATH="$strip_noenv_bin" \
    HOME="/tmp/cloud-test-home" \
    OPENAI_API_KEY="leak-openai" \
    AGY_AUTH_TOKEN="leak-agy-auth" \
    ANTHROPIC_AUTH_TOKEN="leak-anthropic-auth" \
    CLAUDE_CODE_OAUTH_TOKEN="leak-claude-oauth" \
    AWS_SECRET_ACCESS_KEY="leak-aws-secret" \
    NPM_TOKEN="leak-npm-token" \
    GITHUB_TOKEN="leak-github" \
    "$HOST_BASH" "$CLOUD_SETUP" >/dev/null 2>&1 || strip_noenv_rc=$?

strip_ok=true
for log_file in "$npm_env_log" "$brew_env_log" "$npm_noenv_log"; do
    if [[ ! -f "$log_file" ]]; then
        test_fail "expected installer stub log was not created: $log_file"
        strip_ok=false
        break
    fi
    for key_var in \
        OPENAI_API_KEY GEMINI_API_KEY GOOGLE_API_KEY GOOGLE_APPLICATION_CREDENTIALS \
        ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN CLAUDE_CODE_OAUTH_TOKEN AGY_AUTH_TOKEN \
        AWS_SECRET_ACCESS_KEY NPM_TOKEN PERPLEXITY_API_KEY OPENROUTER_API_KEY \
        GITHUB_TOKEN GH_TOKEN AZURE_CLIENT_SECRET CUSTOM_SECRET_TOKEN; do
        if ! grep -Fxq "${key_var}=<unset>" "$log_file"; then
            test_fail "${key_var} was NOT stripped in ${log_file}: $(cat "$log_file")"
            strip_ok=false
            break 2
        fi
    done
    if grep -q "leak-" "$log_file"; then
        test_fail "credential sentinel leaked into ${log_file}"
        strip_ok=false
        break
    fi
done

if [[ "$strip_ok" == "true" ]] &&
   assert_exit_code 0 "$strip_rc" "sanitized setup run should exit 0" &&
   assert_exit_code 0 "$strip_noenv_rc" "sanitized setup /usr/bin/env fallback run should exit 0" &&
   assert_file_not_exists "$cargo_env_log" "cargo must NEVER be invoked even when brew fails under --with-rtk" &&
   assert_file_contains "$npm_env_log" "ARGS=install -g --ignore-scripts @openai/codex@0" "npm received --ignore-scripts and pinned codex spec" &&
   assert_file_contains "$npm_env_log" "HOME=/tmp/cloud-test-home" "allowlisted HOME preserved for npm" &&
   assert_file_contains "$npm_env_log" "TMPDIR=/tmp/cloud-test-tmp" "allowlisted TMPDIR preserved for npm" &&
   assert_file_contains "$npm_env_log" "HTTPS_PROXY=https://proxy.example.test:8080" "allowlisted HTTPS_PROXY preserved for npm" &&
   assert_file_contains "$npm_env_log" "npm_config_cache=/tmp/cloud-test-npm-cache" "allowlisted npm_config_cache preserved for npm" &&
   assert_file_contains "$brew_env_log" "ARGS=install rtk" "brew received install rtk" &&
   assert_file_contains "$brew_env_log" "HOMEBREW_PREFIX=/opt/homebrew" "allowlisted HOMEBREW_PREFIX preserved for brew"; then
    test_pass
fi

# 11. REGRESSION (b): zero curl/wget pipe-to-shell, zero cargo install rtk, and safe --with-rtk brew-only fallback
test_case "zero curl/wget pipe-to-shell or cargo install rtk in script/docs and --with-rtk uses brew only"
pipe_check_rc=0
if grep -Eni '(curl|wget|\|[[:space:]]*(/usr/bin/env[[:space:]]+)?(ba|z|da|k)?sh([[:space:]]|$|;))' "$CLOUD_SETUP" "$CLOUD_DOC" >/dev/null 2>&1; then
    pipe_check_rc=1
fi
cargo_ref_rc=0
if grep -Eni 'cargo[[:space:]]+install[[:space:]]+rtk' "$CLOUD_SETUP" "$CLOUD_DOC" >/dev/null 2>&1; then
    cargo_ref_rc=1
fi

rtk_bin="${TEST_TMP_DIR}/rtk-bin"
make_empty_bin_dir "$rtk_bin"
rtk_curl_log="${TEST_TMP_DIR}/rtk-curl-calls.log"
rtk_cargo_log="${TEST_TMP_DIR}/rtk-cargo-calls.log"
rm -f "$rtk_curl_log" "$rtk_cargo_log"

make_stub_exe "$rtk_bin" "codex" "exit 0"
make_stub_exe "$rtk_bin" "curl" "echo \"\$*\" >> \"$rtk_curl_log\"; exit 0"
make_stub_exe "$rtk_bin" "cargo" "echo \"\$*\" >> \"$rtk_cargo_log\"; exit 0"

rtk_out=""
rtk_rc=0
rtk_out="$(env -i PATH="$rtk_bin" "$HOST_BASH" "$CLOUD_SETUP" --with-rtk 2>&1)" || rtk_rc=$?

# Verify brew happy path and brew-failure path (with cargo present, proving cargo is never invoked)
rtk_brew_bin="${TEST_TMP_DIR}/rtk-brew-bin"
make_empty_bin_dir "$rtk_brew_bin"
rtk_brew_log="${TEST_TMP_DIR}/rtk-brew.log"
rm -f "$rtk_brew_log"
make_stub_exe "$rtk_brew_bin" "codex" "exit 0"
make_stub_exe "$rtk_brew_bin" "brew" "echo \"\$*\" >> \"$rtk_brew_log\"; exit 0"
rtk_brew_rc=0
env -i PATH="$rtk_brew_bin" "$HOST_BASH" "$CLOUD_SETUP" --with-rtk >/dev/null 2>&1 || rtk_brew_rc=$?

rtk_brew_fail_bin="${TEST_TMP_DIR}/rtk-brew-fail-bin"
make_empty_bin_dir "$rtk_brew_fail_bin"
rtk_brew_fail_cargo_log="${TEST_TMP_DIR}/rtk-brew-fail-cargo.log"
rm -f "$rtk_brew_fail_cargo_log"
make_stub_exe "$rtk_brew_fail_bin" "codex" "exit 0"
make_stub_exe "$rtk_brew_fail_bin" "brew" "exit 1"
make_stub_exe "$rtk_brew_fail_bin" "cargo" "echo \"\$*\" >> \"$rtk_brew_fail_cargo_log\"; exit 0"
rtk_brew_fail_rc=0
rtk_brew_fail_out="$(env -i PATH="$rtk_brew_fail_bin" "$HOST_BASH" "$CLOUD_SETUP" --with-rtk 2>&1)" || rtk_brew_fail_rc=$?

if assert_exit_code 0 "$pipe_check_rc" "scripts/cloud-setup.sh and docs/CLOUD-SETUP.md must contain ZERO curl, wget, or pipe-to-shell invocations" &&
   assert_exit_code 0 "$cargo_ref_rc" "scripts/cloud-setup.sh and docs/CLOUD-SETUP.md must contain ZERO cargo install rtk references" &&
   assert_exit_code 0 "$rtk_rc" "--with-rtk without brew should exit 0" &&
   assert_file_not_exists "$rtk_curl_log" "--with-rtk must NEVER invoke curl" &&
   assert_file_not_exists "$rtk_cargo_log" "--with-rtk must NEVER invoke cargo when brew is absent" &&
   assert_contains "$rtk_out" "brew install rtk" "--with-rtk fallback prints manual brew install rtk" &&
   assert_not_contains "$rtk_out" "cargo install rtk" "--with-rtk fallback must NOT print cargo install rtk" &&
   assert_exit_code 0 "$rtk_brew_rc" "--with-rtk via brew should exit 0" &&
   assert_file_contains "$rtk_brew_log" "install rtk" "--with-rtk invokes brew install rtk" &&
   assert_exit_code 0 "$rtk_brew_fail_rc" "--with-rtk when brew fails should exit 0" &&
   assert_file_not_exists "$rtk_brew_fail_cargo_log" "--with-rtk must NEVER invoke cargo when brew fails" &&
   assert_contains "$rtk_brew_fail_out" "brew install rtk" "--with-rtk brew failure prints manual brew install rtk" &&
   assert_not_contains "$rtk_brew_fail_out" "cargo install rtk" "--with-rtk brew failure must NOT mention cargo install rtk"; then
    test_pass
fi

# 12. REGRESSION (c): canonical multi_llm_ready semantics
test_case "multi_llm_ready requires (codex + OPENAI_API_KEY) OR agy, never legacy gemini or PERPLEXITY/OPENROUTER alone"
mllm_gemini_bin="${TEST_TMP_DIR}/mllm-gemini-bin"
make_empty_bin_dir "$mllm_gemini_bin"
make_stub_exe "$mllm_gemini_bin" "gemini" "exit 0"

mllm_codex_bin="${TEST_TMP_DIR}/mllm-codex-bin"
make_empty_bin_dir "$mllm_codex_bin"
make_stub_exe "$mllm_codex_bin" "codex" "exit 0"

mllm_agy_bin="${TEST_TMP_DIR}/mllm-agy-bin"
make_empty_bin_dir "$mllm_agy_bin"
make_stub_exe "$mllm_agy_bin" "agy" "exit 0"

j_legacy_gemini="$(env -i PATH="$mllm_gemini_bin" GEMINI_API_KEY="legacy-key" "$HOST_BASH" "$CLOUD_SETUP" --check --json)"
j_pplx_only="$(env -i PATH="$bare_bin" PERPLEXITY_API_KEY="pplx-key" "$HOST_BASH" "$CLOUD_SETUP" --check --json)"
j_or_only="$(env -i PATH="$bare_bin" OPENROUTER_API_KEY="or-key" "$HOST_BASH" "$CLOUD_SETUP" --check --json)"
j_codex_nokey="$(env -i PATH="$mllm_codex_bin" "$HOST_BASH" "$CLOUD_SETUP" --check --json)"
j_key_nocodex="$(env -i PATH="$bare_bin" OPENAI_API_KEY="sk-key" "$HOST_BASH" "$CLOUD_SETUP" --check --json)"
j_codex_ready="$(env -i PATH="$mllm_codex_bin" OPENAI_API_KEY="sk-key" "$HOST_BASH" "$CLOUD_SETUP" --check --json)"
j_agy_ready="$(env -i PATH="$mllm_agy_bin" "$HOST_BASH" "$CLOUD_SETUP" --check --json)"

if assert_contains "$j_legacy_gemini" '"multi_llm_ready": false' "legacy gemini binary + GEMINI_API_KEY must yield multi_llm_ready=false" &&
   assert_contains "$j_pplx_only" '"multi_llm_ready": false' "PERPLEXITY_API_KEY alone must yield multi_llm_ready=false" &&
   assert_contains "$j_or_only" '"multi_llm_ready": false' "OPENROUTER_API_KEY alone must yield multi_llm_ready=false" &&
   assert_contains "$j_codex_nokey" '"multi_llm_ready": false' "codex without OPENAI_API_KEY must yield multi_llm_ready=false" &&
   assert_contains "$j_key_nocodex" '"multi_llm_ready": false' "OPENAI_API_KEY without codex must yield multi_llm_ready=false" &&
   assert_contains "$j_codex_ready" '"multi_llm_ready": true' "codex + OPENAI_API_KEY must yield multi_llm_ready=true" &&
   assert_contains "$j_agy_ready" '"multi_llm_ready": true' "canonical agy CLI must yield multi_llm_ready=true" &&
   assert_true "json_assert \"\$j_legacy_gemini\" 'd.multi_llm_ready === false && d.ready_providers.codex === false && d.ready_providers.agy === false'" "parsed legacy gemini JSON check" &&
   assert_true "json_assert \"\$j_pplx_only\" 'd.multi_llm_ready === false && d.ready_providers.perplexity === true'" "parsed perplexity-only JSON check" &&
   assert_true "json_assert \"\$j_or_only\" 'd.multi_llm_ready === false && d.ready_providers.openrouter === true'" "parsed openrouter-only JSON check" &&
   assert_true "json_assert \"\$j_codex_ready\" 'd.multi_llm_ready === true && d.ready_providers.codex === true'" "parsed codex-ready JSON check" &&
   assert_true "json_assert \"\$j_agy_ready\" 'd.multi_llm_ready === true && d.ready_providers.agy === true && d.clis.agy === \"present\"'" "parsed agy-ready JSON check"; then
    test_pass
fi

# 13. Unknown flag exits non-zero
test_case "unknown option exits non-zero with helpful error"
bad_rc=0
bad_out="$(env -i PATH="$bare_bin" "$HOST_BASH" "$CLOUD_SETUP" --not-a-real-flag 2>&1)" || bad_rc=$?
if assert_exit_code 2 "$bad_rc" "unknown flag should exit 2" &&
   assert_contains "$bad_out" "unknown option" "error explains unknown option"; then
    test_pass
fi

# 14. docs/CLOUD-SETUP.md covers canonical providers, env -i isolation, --ignore-scripts, pinned spec, verification, and audits
test_case "docs/CLOUD-SETUP.md covers canonical providers, env -i isolation, --ignore-scripts, verification, and audits"
cloud_doc_contents="$(cat "$CLOUD_DOC" 2>/dev/null || true)"
if assert_file_exists "$CLOUD_DOC" "docs/CLOUD-SETUP.md must exist" &&
   assert_file_contains "$CLOUD_DOC" "scripts/cloud-setup.sh" "doc references scripts/cloud-setup.sh" &&
   assert_file_contains "$CLOUD_DOC" "claude.ai/code" "doc references claude.ai/code" &&
   assert_file_contains "$CLOUD_DOC" "@openai/codex@0" "doc uses pinned @openai/codex@0 spec" &&
   assert_file_contains "$CLOUD_DOC" "OCTOPUS_CODEX_NPM_SPEC" "doc documents OCTOPUS_CODEX_NPM_SPEC" &&
   assert_contains "$cloud_doc_contents" 'env -i PATH="$PATH" HOME="$HOME"' "doc paste-in snippet uses strict env -i allowlist" &&
   assert_contains "$cloud_doc_contents" "npm install -g --ignore-scripts" "doc paste-in snippet passes --ignore-scripts" &&
   assert_not_contains "$cloud_doc_contents" "env -u" "doc must not instruct env -u denylist" &&
   assert_not_contains "$cloud_doc_contents" "cargo install rtk" "doc must not instruct cargo install rtk" &&
   assert_file_contains "$CLOUD_DOC" "OPENAI_API_KEY" "doc documents OPENAI_API_KEY" &&
   assert_file_contains "$CLOUD_DOC" "agy" "doc documents canonical agy CLI" &&
   assert_file_contains "$CLOUD_DOC" "cli-session" "doc documents agy cli-session auth" &&
   assert_file_contains "$CLOUD_DOC" "PERPLEXITY_API_KEY" "doc documents PERPLEXITY_API_KEY" &&
   assert_file_contains "$CLOUD_DOC" "OPENROUTER_API_KEY" "doc documents OPENROUTER_API_KEY" &&
   assert_file_contains "$CLOUD_DOC" "Full internet" "doc specifies Full internet network access" &&
   assert_file_contains "$CLOUD_DOC" "bash scripts/cloud-setup.sh --check" "doc shows verification command" &&
   assert_file_contains "$CLOUD_DOC" "brew install rtk" "doc documents manual brew install rtk" &&
   assert_file_contains "$CLOUD_DOC" "/octo:sentinel" "doc cross-references /octo:sentinel" &&
   assert_file_contains "$CLOUD_DOC" "/octo:security" "doc cross-references /octo:security" &&
   assert_not_contains "$cloud_doc_contents" "npm install -g @google/gemini-cli" "doc must not instruct installing retired @google/gemini-cli"; then
    test_pass
fi

# 15. README.md links to docs/CLOUD-SETUP.md and respects <= 270 line budget
test_case "README.md links to docs/CLOUD-SETUP.md and stays within <= 270 lines"
readme_lines="$(wc -l < "$README_FILE" | tr -d '[:space:]')"
if assert_file_contains "$README_FILE" "docs/CLOUD-SETUP.md" "README.md must link to docs/CLOUD-SETUP.md" &&
   assert_true "[[ \"$readme_lines\" -le 270 ]]" "README.md must stay <= 270 lines (got $readme_lines)"; then
    test_pass
fi

test_summary
