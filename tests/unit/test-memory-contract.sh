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

# Memory contract
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Static + behavioural assertions for the memory-provider contract (#220).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
MEM="$PROJECT_ROOT/scripts/lib/memory.sh"
CLAUDE_MEM="$PROJECT_ROOT/scripts/claude-mem-bridge.sh"
MCP_MEM="$PROJECT_ROOT/scripts/mcp-memory-bridge.sh"
AGENTMEMORY="$PROJECT_ROOT/scripts/agentmemory-bridge.sh"

# shellcheck disable=SC1090
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Memory Provider Contract (Issue #220)"

test_contract_file_exists() {
    test_case "lib/memory.sh is present and sourceable"
    [[ -r "$MEM" ]] && bash -n "$MEM" && test_pass || test_fail "lib/memory.sh missing or has syntax errors"
}

test_mcp_bridge_exists() {
    test_case "mcp-memory-bridge.sh exists and is executable"
    [[ -x "$MCP_MEM" ]] && test_pass || test_fail "mcp-memory-bridge.sh missing or not +x"
}

test_agentmemory_bridge_exists() {
    test_case "agentmemory-bridge.sh exists and is executable"
    [[ -x "$AGENTMEMORY" ]] && test_pass || test_fail "agentmemory-bridge.sh missing or not +x"
}

test_claude_mem_bridge_still_exists() {
    test_case "existing claude-mem-bridge.sh is untouched"
    [[ -x "$CLAUDE_MEM" ]] && test_pass || test_fail "claude-mem-bridge.sh should still exist"
}

test_primitives_defined() {
    test_case "contract exposes required primitives"
    # shellcheck disable=SC1090
    ( source "$MEM" && \
      declare -f memory_available >/dev/null && \
      declare -f memory_search    >/dev/null && \
      declare -f memory_observe   >/dev/null && \
      declare -f memory_context   >/dev/null && \
      declare -f memory_backends  >/dev/null && \
      declare -f memory_scope     >/dev/null ) \
      && test_pass || test_fail "one or more memory_* primitives not defined"
}

test_backends_defaults_to_claude_mem() {
    test_case "with no MCP config registered, backends resolves to claude-mem"
    local out
    # shellcheck disable=SC1090
    out=$(env -i "PATH=${PATH}" "OCTOPUS_MEMORY_BACKEND=auto" "CLAUDE_SETTINGS_FILE=/dev/null" \
          "HOME=${TEST_TMP_DIR}/empty-home" \
          bash -c "source '$MEM'; memory_backends")
    if [[ "$(printf '%s' "$out" | head -1)" == "claude-mem" ]]; then
        test_pass
    else
        test_fail "auto-detect should default to claude-mem when no MCP registered (got: $out)"
    fi
}

test_backends_respects_explicit_env() {
    test_case "explicit OCTOPUS_MEMORY_BACKEND is honoured verbatim"
    local out
    # shellcheck disable=SC1090
    out=$(OCTOPUS_MEMORY_BACKEND="agentmemory,mcp-memory-service,claude-mem" \
          bash -c "source '$MEM'; memory_backends" | tr '\n' ',' | sed 's/,$//')
    [[ "$out" == "agentmemory,mcp-memory-service,claude-mem" ]] \
        && test_pass \
        || test_fail "expected agentmemory,mcp-memory-service,claude-mem got: $out"
}

test_backends_detects_mcp_registered() {
    test_case "auto detects mcp-memory-service when present in mcpServers"
    local tmp_settings
    tmp_settings=$(mktemp)
    cat >"$tmp_settings" <<'JSON'
{"mcpServers": {"memory": {"command": "uvx", "args": ["mcp-memory-service"]}}}
JSON
    local out
    # shellcheck disable=SC1090
    out=$(OCTOPUS_MEMORY_BACKEND=auto CLAUDE_SETTINGS_FILE="$tmp_settings" \
          bash -c "source '$MEM'; memory_backends")
    out=$(printf '%s\n' "$out" | sed -n '1p')
    rm -f "$tmp_settings"
    [[ "$out" == "mcp-memory-service" ]] \
        && test_pass \
        || test_fail "expected mcp-memory-service first, got: $out"
}

test_backends_detects_agentmemory_registered() {
    test_case "auto detects agentmemory when present in mcpServers"
    local tmp_settings
    tmp_settings=$(mktemp)
    cat >"$tmp_settings" <<'JSON'
{"mcpServers": {"agentmemory": {"command": "npx", "args": ["-y", "@agentmemory/mcp"]}}}
JSON
    local out
    # shellcheck disable=SC1090
    out=$(OCTOPUS_MEMORY_BACKEND=auto CLAUDE_SETTINGS_FILE="$tmp_settings" \
          bash -c "source '$MEM'; memory_backends")
    out=$(printf '%s\n' "$out" | sed -n '1p')
    rm -f "$tmp_settings"
    [[ "$out" == "agentmemory" ]] \
        && test_pass \
        || test_fail "expected agentmemory first, got: $out"
}

test_backends_detects_agentmemory_registered_in_servers() {
    test_case "auto detects agentmemory when present in servers"
    local tmp_settings
    tmp_settings=$(mktemp)
    cat >"$tmp_settings" <<'JSON'
{"servers": {"memory": {"command": "npx", "args": ["-y", "@agentmemory/mcp"]}}}
JSON
    local out
    # shellcheck disable=SC1090
    out=$(OCTOPUS_MEMORY_BACKEND=auto CLAUDE_SETTINGS_FILE="$tmp_settings" \
          bash -c "source '$MEM'; memory_backends")
    out=$(printf '%s\n' "$out" | sed -n '1p')
    rm -f "$tmp_settings"
    [[ "$out" == "agentmemory" ]] \
        && test_pass \
        || test_fail "expected agentmemory first, got: $out"
}

test_backends_detects_agentmemory_env() {
    test_case "auto detects agentmemory when AGENTMEMORY_URL is set"
    local out
    # shellcheck disable=SC1090
    out=$(OCTOPUS_MEMORY_BACKEND=auto CLAUDE_SETTINGS_FILE=/dev/null \
          AGENTMEMORY_URL=http://localhost:3111 \
          bash -c "source '$MEM'; memory_backends")
    out=$(printf '%s\n' "$out" | sed -n '1p')
    [[ "$out" == "agentmemory" ]] \
        && test_pass \
        || test_fail "expected agentmemory first, got: $out"
}

test_scope_uses_repo_basename() {
    test_case "memory_scope falls back to git repo basename"
    local out expected
    # Derive the expectation from the same source memory_scope uses — git's
    # toplevel — not from PROJECT_ROOT. PROJECT_ROOT is resolved logically
    # (`cd && pwd`, line 7) while `git rev-parse --show-toplevel` resolves
    # symlinks, so the two diverge behind a symlinked checkout and this case
    # failed with `expected 'octo-linked', got: claude-octopus`. The code is
    # right: a scope keyed on the link name would fragment one repo's memory
    # across every path used to reach it. Same class as #712.
    local scope_root
    scope_root=$(git -C "$PROJECT_ROOT" rev-parse --show-toplevel 2>/dev/null || true)
    [[ -n "$scope_root" ]] || scope_root=$(cd -P "$PROJECT_ROOT" && pwd)
    expected=$(basename "$scope_root")
    # shellcheck disable=SC1090
    out=$(cd "$PROJECT_ROOT" && bash -c "source '$MEM'; memory_scope")
    [[ "$out" == "$expected" ]] \
        && test_pass \
        || test_fail "expected '$expected', got: $out"
}

test_scope_env_override_wins() {
    test_case "OCTOPUS_MEMORY_SCOPE overrides auto-detection"
    local out
    # shellcheck disable=SC1090
    out=$(OCTOPUS_MEMORY_SCOPE=myproject bash -c "source '$MEM'; memory_scope")
    [[ "$out" == "myproject" ]] \
        && test_pass \
        || test_fail "expected 'myproject', got: $out"
}

test_mcp_bridge_no_ops_when_cli_missing() {
    test_case "mcp-memory-bridge no-ops gracefully without the CLI"
    local out
    out=$(OCTOPUS_MCP_MEMORY_CMD="this-binary-does-not-exist" "$MCP_MEM" available)
    [[ "$out" == "false" ]] \
        && test_pass \
        || test_fail "expected 'false' when CLI missing, got: $out"
}

test_agentmemory_bridge_no_ops_when_server_missing() {
    test_case "agentmemory-bridge no-ops gracefully without the server"
    local out
    out=$(AGENTMEMORY_URL="http://127.0.0.1:9" AGENTMEMORY_TIMEOUT=1 "$AGENTMEMORY" available)
    [[ "$out" == "false" ]] \
        && test_pass \
        || test_fail "expected 'false' when server missing, got: $out"
}

DEJA="$PROJECT_ROOT/scripts/deja-bridge.sh"

# A stand-in for the deja binary, so detection and the search mapping are
# exercised without deja installed or any real session history read.
_deja_stub() {
    local stub="${TEST_TMP_DIR}/deja-stub/deja"
    mkdir -p "$(dirname "$stub")"
    cat >"$stub" <<'SH'
#!/usr/bin/env bash
if [[ "$1" == "search" ]]; then
if [[ -n "${DEJA_STUB_DELAY:-}" ]]; then
    sleep "$DEJA_STUB_DELAY"
fi
if [[ -n "${DEJA_STUB_JSON:-}" ]]; then
    printf '%s\n' "$DEJA_STUB_JSON"
    exit 0
fi
cat <<'JSON'
{"schema_version":2,"tier":"exact","total":1,"hits":[{"session":{"harness":"codex","id":"abc123","project":"myapp","title":"pool exhausted under load","started":"2026-01-02T03:04:05Z","updated":"2026-01-02T03:10:00Z"},"count":2,"snippets":["raised max_client_conn","transaction mode"],"score":1.5,"tier":"exact"}]}
JSON
fi
SH
    chmod +x "$stub"
    printf '%s' "$stub"
}

test_deja_bridge_exists() {
    test_case "deja-bridge.sh exists and is executable"
    [[ -x "$DEJA" ]] && test_pass || test_fail "deja-bridge.sh missing or not +x"
}

test_backends_detects_deja_registered() {
    test_case "auto detects deja when its MCP server is registered and the CLI is present"
    local tmp_settings stub out
    stub=$(_deja_stub)
    tmp_settings=$(mktemp)
    cat >"$tmp_settings" <<JSON
{"mcpServers": {"deja": {"command": "$stub", "args": ["mcp"]}}}
JSON
    # shellcheck disable=SC1090
    out=$(OCTOPUS_MEMORY_BACKEND=auto CLAUDE_SETTINGS_FILE="$tmp_settings" DEJA_BIN="$stub" \
          HOME="${TEST_TMP_DIR}/empty-home" bash -c "source '$MEM'; memory_backends" | tr '\n' ',' | sed 's/,$//')
    rm -f "$tmp_settings"
    [[ "$out" == "deja,claude-mem" ]] \
        && test_pass \
        || test_fail "expected deja,claude-mem got: $out"
}

test_backends_detects_deja_plugin() {
    test_case "auto detects deja when its Claude Code plugin is enabled"
    local tmp_settings stub out
    stub=$(_deja_stub)
    tmp_settings=$(mktemp)
    cat >"$tmp_settings" <<'JSON'
{"enabledPlugins": {"deja-vu@deja-vu": true}}
JSON
    # shellcheck disable=SC1090
    out=$(OCTOPUS_MEMORY_BACKEND=auto CLAUDE_SETTINGS_FILE="$tmp_settings" DEJA_BIN="$stub" \
          HOME="${TEST_TMP_DIR}/empty-home" bash -c "source '$MEM'; memory_backends" | head -1)
    rm -f "$tmp_settings"
    [[ "$out" == "deja" ]] \
        && test_pass \
        || test_fail "expected deja first, got: $out"
}

test_backends_skips_deja_without_cli() {
    test_case "a registered deja without the CLI on PATH is not selected"
    local tmp_settings out
    tmp_settings=$(mktemp)
    cat >"$tmp_settings" <<'JSON'
{"mcpServers": {"deja": {"command": "deja", "args": ["mcp"]}}}
JSON
    # shellcheck disable=SC1090
    out=$(OCTOPUS_MEMORY_BACKEND=auto CLAUDE_SETTINGS_FILE="$tmp_settings" DEJA_BIN="this-binary-does-not-exist" \
          HOME="${TEST_TMP_DIR}/empty-home" bash -c "source '$MEM'; memory_backends" | head -1)
    rm -f "$tmp_settings"
    [[ "$out" == "claude-mem" ]] \
        && test_pass \
        || test_fail "expected claude-mem first, got: $out"
}

test_deja_bridge_no_ops_when_cli_missing() {
    test_case "deja-bridge no-ops gracefully without the CLI"
    local avail found
    avail=$(DEJA_BIN="this-binary-does-not-exist" "$DEJA" available)
    found=$(DEJA_BIN="this-binary-does-not-exist" "$DEJA" search "anything" 5)
    [[ "$avail" == "false" && -z "$found" ]] \
        && test_pass \
        || test_fail "expected 'false' and no results when CLI missing, got: $avail / $found"
}

test_deja_bridge_search_maps_hits() {
    test_case "deja-bridge search returns a JSON array of sessions"
    command -v jq >/dev/null 2>&1 || { test_skip "jq not installed"; return; }
    local stub out
    stub=$(_deja_stub)
    out=$(DEJA_BIN="$stub" "$DEJA" search "pool exhausted" 5 myapp)
    [[ "$(printf '%s' "$out" | jq -r '.[0].session_id + " " + .[0].harness + " " + .[0].source')" == "abc123 codex deja" ]] \
        && test_pass \
        || test_fail "unexpected search output: $out"
}

test_deja_bridge_search_skips_relevance_tier() {
    test_case "deja-bridge search returns nothing when deja only has nearest matches"
    command -v jq >/dev/null 2>&1 || { test_skip "jq not installed"; return; }
    local stub out
    stub=$(_deja_stub)
    sed -i.bak 's/"tier":"exact"/"tier":"relevance"/g' "$stub" && rm -f "$stub.bak"
    out=$(DEJA_BIN="$stub" "$DEJA" search "pool exhausted" 5 myapp)
    [[ -z "$out" || "$out" == "[]" ]] \
        && test_pass \
        || test_fail "expected no results for a relevance-tier answer, got: $out"
}

test_deja_bridge_search_rejects_incomplete_sessions() {
    test_case "deja-bridge ignores hits without a session id and harness"
    command -v jq >/dev/null 2>&1 || { test_skip "jq not installed"; return; }
    local stub out payload
    stub=$(_deja_stub)
    payload='{"schema_version":2,"tier":"exact","hits":[{"session":{"title":"incomplete"},"snippets":["not a usable session"]}]}'
    out=$(DEJA_BIN="$stub" DEJA_STUB_JSON="$payload" "$DEJA" search "anything" 5)
    [[ -z "$out" || "$out" == "[]" ]] \
        && test_pass \
        || test_fail "expected incomplete sessions to be ignored, got: $out"
}

test_deja_bridge_search_is_bounded_without_external_timeout() {
    test_case "deja-bridge enforces DEJA_TIMEOUT with the portable supervisor"
    command -v jq >/dev/null 2>&1 || { test_skip "jq not installed"; return; }
    local stub out started elapsed
    stub=$(_deja_stub)
    started=$(date +%s)
    out=$(DEJA_BIN="$stub" DEJA_TIMEOUT=1 DEJA_STUB_DELAY=5 "$DEJA" search "anything" 5)
    elapsed=$(( $(date +%s) - started ))
    if [[ -z "$out" && "$elapsed" -lt 4 ]]; then
        test_pass
    else
        test_fail "expected timeout before 4s with no output, got ${elapsed}s / $out"
    fi
}

test_contract_file_exists
test_mcp_bridge_exists
test_deja_bridge_exists
test_deja_bridge_search_skips_relevance_tier
test_deja_bridge_search_rejects_incomplete_sessions
test_deja_bridge_search_is_bounded_without_external_timeout
test_agentmemory_bridge_exists
test_claude_mem_bridge_still_exists
test_primitives_defined
test_backends_defaults_to_claude_mem
test_backends_respects_explicit_env
test_backends_detects_mcp_registered
test_backends_detects_agentmemory_registered
test_backends_detects_agentmemory_registered_in_servers
test_backends_detects_agentmemory_env
test_scope_uses_repo_basename
test_scope_env_override_wins
test_mcp_bridge_no_ops_when_cli_missing
test_agentmemory_bridge_no_ops_when_server_missing
test_backends_detects_deja_registered
test_backends_detects_deja_plugin
test_backends_skips_deja_without_cli
test_deja_bridge_no_ops_when_cli_missing
test_deja_bridge_search_maps_hits

test_summary
)
group_status=$?
set -e
record_group memory-contract "$group_status"

# Agentmemory integration
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Static assertions for agentmemory companion compatibility.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "agentmemory companion integration"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

BRIDGE="$PROJECT_ROOT/scripts/agentmemory-bridge.sh"
MEMORY_LIB="$PROJECT_ROOT/scripts/lib/memory.sh"
DOCTOR="$PROJECT_ROOT/scripts/lib/doctor.sh"
SETUP="$PROJECT_ROOT/commands/setup.md"
CURSOR_SETUP="$PROJECT_ROOT/.cursor-plugin/commands/octo-setup.md"
README="$PROJECT_ROOT/README.md"

if [[ -x "$BRIDGE" ]]; then
    pass "agentmemory bridge exists and is executable"
else
    fail "agentmemory bridge exists and is executable" "missing or not executable"
fi

for cmd in available search observe context; do
    if grep -q "${cmd})" "$BRIDGE"; then
        pass "agentmemory bridge subcommand: $cmd"
    else
        fail "agentmemory bridge subcommand: $cmd" "case dispatch missing for $cmd"
    fi
done

if grep -q '@agentmemory/mcp' "$MEMORY_LIB" && grep -q 'agentmemory-bridge.sh' "$MEMORY_LIB"; then
    pass "memory contract detects and invokes agentmemory"
else
    fail "memory contract detects and invokes agentmemory" "missing detection or bridge invocation"
fi

if grep -q 'companion-agentmemory' "$DOCTOR"; then
    pass "doctor reports agentmemory companion"
else
    fail "doctor reports agentmemory companion" "no companion-agentmemory doctor check"
fi

for file in "$SETUP" "$CURSOR_SETUP"; do
    if grep -q 'agentmemory connect' "$file" && grep -q 'OCTOPUS_MEMORY_BACKEND=agentmemory' "$file"; then
        pass "setup docs include agentmemory path: $(basename "$file")"
    else
        fail "setup docs include agentmemory path: $(basename "$file")" "missing agentmemory setup guidance"
    fi
done

if grep -q 'github.com/rohitg00/agentmemory' "$README"; then
    pass "README mentions agentmemory"
else
    fail "README mentions agentmemory" "missing README mention"
fi

test_summary
)
group_status=$?
set -e
record_group agentmemory-integration "$group_status"

# Claude mem integration
set +e
(
prepare_group 3 || exit 1
set +uo pipefail
# Tests for claude-mem companion integration (v9.0.0)
# Validates: bridge script, doctor check, skill hints, observation wiring, provider report card
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "claude-mem companion integration (v9.0.0)"

ORCH_MAIN="$PROJECT_ROOT/scripts/orchestrate.sh"
# Combined search target (functions decomposed to lib/ in v9.7.7+)
ORCH=$(mktemp)
trap 'rm -f "$ORCH"' EXIT
cat "$ORCH_MAIN" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ORCH" 2>/dev/null
BRIDGE="$PROJECT_ROOT/scripts/claude-mem-bridge.sh"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── 1. Bridge script exists and is executable ────────────────────────

if [[ -x "$BRIDGE" ]]; then
    pass "claude-mem-bridge.sh exists and is executable"
else
    fail "claude-mem-bridge.sh exists and is executable" "missing or not executable"
fi

# ── 2. Bridge script has all subcommands ─────────────────────────────

for cmd in available search observe context; do
    if grep -c "${cmd})" "$BRIDGE" >/dev/null 2>&1; then
        pass "Bridge subcommand: $cmd"
    else
        fail "Bridge subcommand: $cmd" "case dispatch missing for $cmd"
    fi
done

# ── 3. Bridge has fault-tolerant curl (max-time, 2>/dev/null) ────────

if grep -c 'max-time' "$BRIDGE" >/dev/null 2>&1; then
    pass "Bridge uses curl timeout (max-time)"
else
    fail "Bridge uses curl timeout" "no max-time in curl calls"
fi

if grep -c '2>/dev/null' "$BRIDGE" >/dev/null 2>&1; then
    pass "Bridge suppresses stderr (fault-tolerant)"
else
    fail "Bridge suppresses stderr" "missing 2>/dev/null"
fi

# ── 4. Doctor check for companion plugin ─────────────────────────────

if grep -c 'companion-claude-mem' "$ORCH" >/dev/null 2>&1; then
    pass "Doctor: companion-claude-mem check exists"
else
    fail "Doctor: companion-claude-mem check exists" "no doctor_add for companion-claude-mem"
fi

if grep -c 'thedotmack/claude-mem' "$ORCH" >/dev/null 2>&1; then
    pass "Doctor: checks thedotmack/claude-mem plugin cache"
else
    fail "Doctor: checks thedotmack/claude-mem plugin cache" "no plugin cache path check"
fi

# ── 5. Skill hints for claude-mem MCP tools ──────────────────────────

for skill in flow-discover flow-define flow-develop flow-deliver; do
    if grep -c 'claude-mem' <<< "$(read_claude_skill_contract "$skill")" >/dev/null 2>&1; then
        pass "Skill hint: ${skill}.md mentions claude-mem"
    else
        fail "Skill hint: ${skill}.md mentions claude-mem" "no claude-mem reference"
    fi
done

for skill in skill-debate skill-deep-research; do
    if grep -c 'claude-mem' <<< "$(read_claude_skill_contract "$skill")" >/dev/null 2>&1; then
        pass "Skill hint: ${skill}.md mentions claude-mem"
    else
        fail "Skill hint: ${skill}.md mentions claude-mem" "no claude-mem reference"
    fi
done

# ── 6. Smart router claude-mem hint ──────────────────────────────────

if grep -c 'claude-mem' "$PROJECT_ROOT/commands/auto.md" >/dev/null 2>&1; then
    pass "Smart router: auto.md mentions claude-mem"
else
    fail "Smart router: auto.md mentions claude-mem" "no claude-mem reference in router"
fi

# ── 7. Observation wiring in save_session_checkpoint ─────────────────

# v9.22.0 memory refactor: save_session_checkpoint now routes through memory_observe
# (lib/memory.sh), which delegates to the claude-mem or mcp-memory-service bridge.
# Accept either the legacy direct-bridge call or the new façade.
if grep -qE 'bridge_script.*observe|claude-mem-bridge.*observe|memory_observe[[:space:]]|"\$bridge"[[:space:]]+observe' "$ORCH"; then
    pass "Wired: save_session_checkpoint calls bridge observe (or memory_observe façade)"
else
    fail "Wired: save_session_checkpoint calls bridge observe" "no bridge observe or memory_observe call found"
fi

# ── 8. SessionStart memory hook queries the memory contract ──────────

if grep -c 'memory_context\|scripts/lib/memory.sh' "$PROJECT_ROOT/hooks/session-start-memory.sh" >/dev/null 2>&1; then
    pass "Wired: session-start-memory.sh queries memory contract context"
else
    fail "Wired: session-start-memory.sh queries memory contract context" "no memory contract reference in hook"
fi

# ── 9. Provider report card function exists ──────────────────────────

if grep -c 'print_provider_report' "$ORCH" >/dev/null 2>&1; then
    pass "Function: print_provider_report exists"
else
    fail "Function: print_provider_report exists" "no print_provider_report function"
fi

# ── 10. Provider report card called at end of review_run ─────────────

report_context=$(grep -A2 'render_terminal_report' "$ORCH" | grep -c 'print_provider_report' || true)
if [[ $report_context -gt 0 ]]; then
    pass "Wired: print_provider_report called in review_run"
else
    # Check broader — might be after the terminal report block
    if grep -c 'print_provider_report.*provider_status_file' "$ORCH" >/dev/null 2>&1; then
        pass "Wired: print_provider_report called in review_run"
    else
        fail "Wired: print_provider_report called in review_run" "not called after findings output"
    fi
fi

# ── 11. Persistent fallback history in review ───────────────────────

if grep -c 'provider-fallbacks.log' "$PROJECT_ROOT/scripts/lib/review.sh" >/dev/null 2>&1; then
    pass "Review: records provider-fallbacks.log"
else
    fail "Review: records provider-fallbacks.log" "no fallback log reference in review"
fi

if grep -F -c 'Provider failure details:' "$PROJECT_ROOT/scripts/lib/review.sh" >/dev/null 2>&1; then
    pass "Review: reports provider fallbacks after output"
else
    fail "Review: reports provider fallbacks after output" "no post-output fallback report"
fi

# ── 12. Review default focus is all areas ────────────────────────────

if grep -c '"correctness","security","architecture","tdd"' "$ORCH" >/dev/null 2>&1; then
    pass "Review: default focus includes all 4 areas"
else
    fail "Review: default focus includes all 4 areas" "focus default not updated to all areas"
fi

# ── 13. Review auto-skip in pipeline context ─────────────────────────

if grep -c 'OCTOPUS_WORKFLOW_PHASE' "$PROJECT_ROOT/commands/review.md" >/dev/null 2>&1; then
    pass "Review: auto-skips prompts in pipeline context"
else
    fail "Review: auto-skips prompts in pipeline context" "no OCTOPUS_WORKFLOW_PHASE check in review.md"
fi

# ── 14. Codex auth preflight in review_run ───────────────────────────

if grep -c 'check_codex_auth_freshness' "$ORCH" >/dev/null 2>&1; then
    # Verify it's in review_run context, not just the function definition
    review_context=$(sed -n '/^review_run()/,/^}/p' "$ORCH" | grep -c 'check_codex_auth_freshness' || true)
    if [[ $review_context -gt 0 ]]; then
        pass "Review: Codex auth preflight wired in review_run"
    else
        fail "Review: Codex auth preflight wired in review_run" "check_codex_auth_freshness exists but not in review_run"
    fi
fi

# ── 15. Fallback status tracking in review_run ───────────────────────

if grep -c 'provider_status_file' "$ORCH" >/dev/null 2>&1; then
    pass "Review: provider status tracking file used"
else
    fail "Review: provider status tracking file used" "no provider_status_file in review_run"
fi
test_summary
)
group_status=$?
set -e
record_group claude-mem-integration "$group_status"

# Observation importance
set +e
(
prepare_group 4 || exit 1
set +uo pipefail
# Tests observation importance scoring (v8.19.0)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Observation Importance Scoring"

# Combined search target (functions decomposed to lib/ in v9.7.7+)
ALL_SRC=$(mktemp)
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null

test_score_importance_function_exists() {
    test_case "score_importance function exists"

    if grep -q "score_importance()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "score_importance function not found"
    fi
}

test_search_observations_function_exists() {
    test_case "search_observations function exists"

    if grep -q "search_observations()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "search_observations function not found"
    fi
}

test_importance_in_decision_format() {
    test_case "Importance field added to structured decision format"

    if grep -A 50 "write_structured_decision()" "$ALL_SRC" | grep -q "Importance"; then
        test_pass
    else
        test_fail "Importance field not in write_structured_decision"
    fi
}

test_importance_auto_scoring() {
    test_case "write_structured_decision auto-scores importance"

    if grep -A 30 "write_structured_decision()" "$ALL_SRC" | grep -q "score_importance"; then
        test_pass
    else
        test_fail "Auto-scoring via score_importance not found"
    fi
}

test_importance_base_scores() {
    test_case "Base scores match spec (security-finding=8, quality-gate=7)"

    local func_body
    func_body=$(sed -n '/^score_importance()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "security-finding.*8" && \
       echo "$func_body" | grep -q "quality-gate.*7" && \
       echo "$func_body" | grep -q "debate-synthesis.*6" && \
       echo "$func_body" | grep -q "phase-completion.*5"; then
        test_pass
    else
        test_fail "Base scores don't match spec"
    fi
}

test_importance_confidence_adjustment() {
    test_case "Confidence adjusts importance (+1 high, -1 low)"

    local func_body
    func_body=$(sed -n '/^score_importance()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "high.*+.*1\|base_score + 1" && \
       echo "$func_body" | grep -q "low.*-.*1\|base_score - 1"; then
        test_pass
    else
        test_fail "Confidence adjustment not found"
    fi
}

test_importance_clamped() {
    test_case "Importance is clamped to 1-10"

    local func_body
    func_body=$(sed -n '/^score_importance()/,/^}/p' "$ALL_SRC")

    if echo "$func_body" | grep -q "lt 1" && echo "$func_body" | grep -q "gt 10"; then
        test_pass
    else
        test_fail "Clamping to 1-10 not found"
    fi
}

test_high_importance_in_embrace() {
    test_case "High-importance observations injected into embrace workflow"

    if grep -A 10 "cleanup_expired_checkpoints" "$ALL_SRC" | grep -q "search_observations"; then
        test_pass
    else
        test_fail "High-importance injection not found in embrace_full_workflow"
    fi
}

test_dry_run_with_importance() {
    test_case "Dry-run works with importance scoring code"

    local output
    output=$("$PROJECT_ROOT/scripts/orchestrate.sh" -n probe "test" 2>&1)
    local exit_code=$?
    if [[ $exit_code -eq 130 ]]; then
        exit 130
    fi

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed ($exit_code): ${output:0:200}"
    fi
}

# Run tests
test_score_importance_function_exists
test_search_observations_function_exists
test_importance_in_decision_format
test_importance_auto_scoring
test_importance_base_scores
test_importance_confidence_adjustment
test_importance_clamped
test_high_importance_in_embrace
test_dry_run_with_importance

rm -f "$ALL_SRC"
test_summary
)
group_status=$?
set -e
record_group observation-importance "$group_status"

# Session auto memory path
set +e
(
prepare_group 5 || exit 1
set +uo pipefail
# Session hooks must never treat the project root as Claude's memory storage.
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Project-scoped session auto-memory (#1183)"

fixture="$TEST_TMP_DIR/session-memory"
mkdir -p "$fixture"

prepare_case() {
    case_root="$fixture/$1"
    case_home="$case_root/home"
    case_project="$case_root/project.with spaces"
    mkdir -p "$case_home/.claude-octopus" "$case_project"
    touch "$case_home/.claude-octopus/.setup-complete"
    printf '%s\n' '{"autonomy":"supervised","providers":"codex","workflow":"review","total_agent_calls":1,"errors":[]}' \
        > "$case_home/.claude-octopus/session.json"
    encoded="${case_project//[^a-zA-Z0-9]/-}"
    case_memory="$case_home/.claude/projects/$encoded/memory"
}

run_hook() {
    local hook="$1"; shift
    (
        cd "$case_project" || exit 1
        env -u CLAUDE_CONFIG_DIR HOME="$case_home" CLAUDE_PROJECT_DIR="$case_project" \
            CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" OCTOPUS_SESSION_MEMORY=on \
            "$@" bash "$PROJECT_ROOT/hooks/$hook.sh" </dev/null
    ) > "$case_root/$hook.out" 2> "$case_root/$hook.err"
}

test_case "no auto-memory directory means no project-tree memory writes"
prepare_case missing
if run_hook session-end && [[ ! -e "$case_project/memory" ]]; then
    test_pass
else
    test_fail "session-end created memory in the user's working tree"
fi

test_case "preferences and learnings go to this project's existing memory directory"
prepare_case existing
mkdir -p "$case_memory"
if run_hook session-end && [[ ! -e "$case_project/memory" ]] \
    && grep -q 'Preferred autonomy: supervised' "$case_memory/octopus-preferences.md" \
    && grep -q 'Workflow: review' "$case_memory/octopus-learnings.md"; then
    test_pass
else
    test_fail "preferences or learnings missed the matching auto-memory directory"
fi

test_case "an unrelated project's memory is never used as fallback"
prepare_case unrelated
other_memory="$case_home/.claude/projects/other-project/memory"
mkdir -p "$other_memory"
printf 'unrelated preferences\n' > "$other_memory/octopus-preferences.md"
if run_hook session-end && [[ ! -e "$case_project/memory" ]] \
    && [[ "$(cat "$other_memory/octopus-preferences.md")" == 'unrelated preferences' ]] \
    && [[ ! -e "$other_memory/octopus-learnings.md" ]]; then
    test_pass
else
    test_fail "session memory escaped to the repository or another project"
fi

test_case "CWD selects the same memory directory when CLAUDE_PROJECT_DIR is absent"
prepare_case cwd
mkdir -p "$case_memory"
if run_hook session-end env -u CLAUDE_PROJECT_DIR \
    && [[ -f "$case_memory/octopus-preferences.md" && ! -e "$case_project/memory" ]]; then
    test_pass
else
    test_fail "CWD fallback did not resolve the exact project"
fi

test_case "custom CLAUDE_CONFIG_DIR is honored without writing to the project"
prepare_case custom-config
custom_config="$case_root/custom config"
custom_memory="$custom_config/projects/$encoded/memory"
mkdir -p "$custom_memory"
if run_hook session-end env "CLAUDE_CONFIG_DIR=$custom_config" \
    && [[ -f "$custom_memory/octopus-preferences.md" && ! -e "$case_project/memory" ]]; then
    test_pass
else
    test_fail "custom Claude configuration root was ignored"
fi

test_case "SessionStart restores from the same directory and ignores repository memory"
prepare_case restore
mkdir -p "$case_memory" "$case_project/memory"
printf '%s\n' '- Preferred autonomy: supervised' '- Provider config: codex' > "$case_memory/octopus-preferences.md"
printf '%s\n' '- Preferred autonomy: autonomous' > "$case_project/memory/octopus-preferences.md"
if run_hook session-start-memory \
    && jq -e '.autonomy == "supervised" and .restored_from_memory == true' \
        "$case_home/.claude-octopus/session.json" >/dev/null; then
    test_pass
else
    test_fail "SessionStart restored repository-local preferences instead of project auto-memory"
fi

test_case "SessionStart also honors a custom Claude configuration root"
prepare_case restore-custom
custom_config="$case_root/custom config"
mkdir -p "$custom_config/projects/$encoded/memory"
printf '%s\n' '- Preferred autonomy: manual' > "$custom_config/projects/$encoded/memory/octopus-preferences.md"
if run_hook session-start-memory env "CLAUDE_CONFIG_DIR=$custom_config" \
    && jq -e '.autonomy == "manual" and .restored_from_memory == true' \
        "$case_home/.claude-octopus/session.json" >/dev/null; then
    test_pass
else
    test_fail "SessionStart used a different memory mapping than SessionEnd"
fi

if [[ "$(id -u)" -eq 0 ]]; then
    test_case "auto-memory permission failures"
    test_skip "root bypasses the permission restrictions exercised here"
else
    for permission_case in unwritable:500 unreadable:300 unsearchable:600; do
        label="${permission_case%:*}"
        test_case "SessionEnd skips an $label auto-memory directory"
        prepare_case "$label"
        mkdir -p "$case_memory"
        chmod "${permission_case#*:}" "$case_memory"
        hook_status=0
        run_hook session-end || hook_status=$?
        chmod 700 "$case_memory"
        if [[ "$hook_status" -eq 0 && ! -e "$case_memory/octopus-preferences.md" \
            && ! -e "$case_memory/octopus-learnings.md" ]]; then
            test_pass
        else
            test_fail "inaccessible memory was used or made SessionEnd fail"
        fi
    done

    test_case "SessionStart restores readable preferences from a read-only directory"
    prepare_case readonly-restore
    mkdir -p "$case_memory"
    printf '%s\n' '- Preferred autonomy: manual' > "$case_memory/octopus-preferences.md"
    chmod 500 "$case_memory"
    hook_status=0
    run_hook session-start-memory || hook_status=$?
    chmod 700 "$case_memory"
    if [[ "$hook_status" -eq 0 ]] && jq -e '.autonomy == "manual" and .restored_from_memory == true' \
        "$case_home/.claude-octopus/session.json" >/dev/null; then
        test_pass
    else
        test_fail "read-only memory prevented restoration of readable preferences"
    fi

    test_case "SessionStart skips an unreadable preferences file"
    prepare_case unreadable-prefs
    mkdir -p "$case_memory"
    printf '%s\n' '- Preferred autonomy: manual' > "$case_memory/octopus-preferences.md"
    chmod 000 "$case_memory/octopus-preferences.md"
    hook_status=0
    run_hook session-start-memory || hook_status=$?
    chmod 600 "$case_memory/octopus-preferences.md"
    if [[ "$hook_status" -eq 0 ]] && jq -e '.autonomy == "supervised" and (.restored_from_memory != true)' \
        "$case_home/.claude-octopus/session.json" >/dev/null; then
        test_pass
    else
        test_fail "unreadable preferences changed state or made SessionStart fail"
    fi

    test_case "SessionEnd preserves a read-only preferences file without failing"
    prepare_case readonly-prefs
    mkdir -p "$case_memory"
    printf 'protected preferences\n' > "$case_memory/octopus-preferences.md"
    chmod 400 "$case_memory/octopus-preferences.md"
    hook_status=0
    run_hook session-end || hook_status=$?
    chmod 600 "$case_memory/octopus-preferences.md"
    if [[ "$hook_status" -eq 0 && "$(cat "$case_memory/octopus-preferences.md")" == 'protected preferences' ]]; then
        test_pass
    else
        test_fail "read-only preferences were changed or made SessionEnd fail"
    fi

    test_case "SessionEnd preserves unreadable learnings without failing"
    prepare_case unreadable-learnings
    mkdir -p "$case_memory"
    printf 'protected learnings\n' > "$case_memory/octopus-learnings.md"
    chmod 000 "$case_memory/octopus-learnings.md"
    hook_status=0
    run_hook session-end || hook_status=$?
    chmod 600 "$case_memory/octopus-learnings.md"
    if [[ "$hook_status" -eq 0 && "$(cat "$case_memory/octopus-learnings.md")" == 'protected learnings' ]]; then
        test_pass
    else
        test_fail "unreadable learnings were changed or made SessionEnd fail"
    fi
fi

# Literal fixtures independently pin Claude Code's project-key convention.
# Dots, underscores, spaces and parentheses become dashes, not only slashes.
source "$PROJECT_ROOT/hooks/helpers/claude-project-memory.sh"
while IFS='|' read -r native_project native_key; do
    test_case "native Claude project key for $native_project"
    prepare_case "native-$native_key"
    native_memory="$case_home/.claude/projects/$native_key/memory"
    mkdir -p "$native_memory"
    native_result="$(CLAUDE_PROJECT_DIR="$native_project" \
        CLAUDE_CONFIG_DIR="$case_home/.claude" octo_claude_project_memory_dir)"
    if [[ "$native_result" == "$native_memory" ]]; then
        test_pass
    else
        test_fail "literal Claude project-key fixture did not resolve"
    fi
done <<'NATIVE_PROJECT_KEYS'
/home/octopus/my.app|-home-octopus-my-app
/home/octopus/proj_v2|-home-octopus-proj-v2
/home/octopus/work (copy)|-home-octopus-work--copy-
NATIVE_PROJECT_KEYS

test_case "slash-only punctuation key is not an auto-memory fallback"
prepare_case slash-only
mkdir -p "$case_home/.claude/projects/-home-octopus-my.app/memory"
if native_result="$(CLAUDE_PROJECT_DIR=/home/octopus/my.app \
    CLAUDE_CONFIG_DIR="$case_home/.claude" octo_claude_project_memory_dir)"; then
    test_fail "resolved a directory that preserves punctuation in the project key"
else
    test_pass
fi

test_summary
)
group_status=$?
set -e
record_group session-auto-memory-path "$group_status"

(( group_failures == 0 ))
