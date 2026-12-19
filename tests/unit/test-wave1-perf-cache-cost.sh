#!/usr/bin/env bash
# Unit tests for Wave 1 Worker C:
# - Boot performance (CC version cache, lazy council defaults, orchestrate.sh line cap)
# - SEC-5 OpenRouter curl --config stdin auth (no argv secret)
# - SEC-4 fail-closed get_tool_policy default
# - Prompt-cache alignment (static prefix strictly before **Task:**, session-stable earned-skills nonce, no redundant select_curated_agent)
# - L-1 multi-line PEM private key redaction in sanitize_secrets
# - Cost tariffs (cache_read, cache_write, reasoning) & role-aware output caps
# - Parallel dispatch stagger & wave-scoped git metadata cache
# - CI & supply-chain hardening (SHA pins, persist-credentials: false, output redaction, Makefile lockfile ci)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "wave1 perf, prompt-cache, cost tariffs, dispatch & CI hardening"

# ── 1. orchestrate.sh line-count invariant ────────────────────────────────────
test_case "orchestrate.sh remains <= 3400 lines"
orch_lines="$(wc -l < "$PROJECT_ROOT/scripts/orchestrate.sh" | tr -d ' ')"
if [[ "$orch_lines" -le 3400 ]]; then
    test_pass
else
    test_fail "scripts/orchestrate.sh has $orch_lines lines (max 3400)"
fi

# ── 2. CC version cache (0600, keyed by binary path+mtime/size, fresh for mocks) ─
test_case "detect_claude_code_version caches per binary path+stat with 0600 perms and invalidates on binary change"
cc_dir="$TEST_TMP_DIR/cc-cache-test"
mkdir -p "$cc_dir/bin1" "$cc_dir/bin2" "$cc_dir/tmp"
cc_hits="$cc_dir/hits"
cat > "$cc_dir/bin1/claude" <<'EOF'
#!/usr/bin/env bash
echo hit >> "$CC_HITS_FILE"
case "${1:-}" in
  --version) echo "2.1.350 (Claude Code)" ;;
  --help) echo "usage: claude --effort high" ;;
  *) echo "ok" ;;
esac
EOF
cat > "$cc_dir/bin2/claude" <<'EOF'
#!/usr/bin/env bash
echo hit2 >> "$CC_HITS_FILE"
case "${1:-}" in
  --version) echo "2.1.351 (Claude Code)" ;;
  --help) echo "usage: claude" ;;
  *) echo "ok" ;;
esac
EOF
chmod +x "$cc_dir/bin1/claude" "$cc_dir/bin2/claude"
if (
    export TMPDIR="$cc_dir/tmp" CC_HITS_FILE="$cc_hits" OCTOPUS_HOST=claude OCTOPUS_DISABLE_BARE=1
    unset OCTOPUS_CLAUDE_BIN OCTOPUS_TEST_VERSION OCTOPUS_DISABLE_VERSION_CACHE OCTOPUS_SKIP_PROVIDER_PROBES
    source "$PROJECT_ROOT/scripts/lib/providers.sh"
    log() { :; }
    PATH="$cc_dir/bin1:$PATH" detect_claude_code_version >/dev/null 2>&1
    [[ "$CLAUDE_CODE_VERSION" == "2.1.350" && "$SUPPORTS_EFFORT_CLI_FLAG" == "true" ]] || exit 1
    first_hits=$(wc -l < "$cc_hits" | tr -d ' ')
    cache_file="$cc_dir/tmp/octo-cc-ver-${UID:-$(id -u)}.cache"
    [[ -f "$cache_file" ]] || exit 2
    perms="$(stat -c '%a' "$cache_file" 2>/dev/null || stat -f '%Lp' "$cache_file" 2>/dev/null)"
    [[ "$perms" == "600" ]] || exit 3

    # Warm call must hit cache (0 new invocations of claude)
    CLAUDE_CODE_VERSION=""
    SUPPORTS_EFFORT_CLI_FLAG=false
    PATH="$cc_dir/bin1:$PATH" detect_claude_code_version >/dev/null 2>&1
    [[ "$CLAUDE_CODE_VERSION" == "2.1.350" && "$SUPPORTS_EFFORT_CLI_FLAG" == "true" ]] || exit 4
    second_hits=$(wc -l < "$cc_hits" | tr -d ' ')
    [[ "$first_hits" == "$second_hits" ]] || exit 5

    # Mocked different binary path must NOT read stale cache
    CLAUDE_CODE_VERSION=""
    SUPPORTS_EFFORT_CLI_FLAG=false
    PATH="$cc_dir/bin2:$PATH" detect_claude_code_version >/dev/null 2>&1
    [[ "$CLAUDE_CODE_VERSION" == "2.1.351" && "$SUPPORTS_EFFORT_CLI_FLAG" == "false" ]] || exit 6

    # Configured OCTOPUS_CLAUDE_BIN wrappers must always be reprobed so changing a
    # wrapper's backend (via PATH or replacement) is never masked by a stale cache.
    mkdir -p "$cc_dir/backend-yes" "$cc_dir/backend-no"
    cat > "$cc_dir/backend-yes/real-cli" <<'BE1'
#!/usr/bin/env bash
echo "usage: real-cli --effort high"
BE1
    cat > "$cc_dir/backend-no/real-cli" <<'BE2'
#!/usr/bin/env bash
echo "usage: real-cli basic"
BE2
    cat > "$cc_dir/wrapper" <<'WRAP1'
#!/usr/bin/env bash
echo wrap >> "$CC_HITS_FILE"
exec real-cli "$@"
WRAP1
    chmod +x "$cc_dir/backend-yes/real-cli" "$cc_dir/backend-no/real-cli" "$cc_dir/wrapper"
    CLAUDE_CODE_VERSION=""
    SUPPORTS_EFFORT_CLI_FLAG=false
    PATH="$cc_dir/bin1:$cc_dir/backend-yes:$PATH" OCTOPUS_CLAUDE_BIN="$cc_dir/wrapper" detect_claude_code_version >/dev/null 2>&1
    [[ "$SUPPORTS_EFFORT_CLI_FLAG" == "true" ]] || exit 7
    hits_after_wrap1=$(wc -l < "$cc_hits" | tr -d ' ')
    # Switching PATH-resolved backend to one without --effort MUST reprobe and return false
    CLAUDE_CODE_VERSION=""
    SUPPORTS_EFFORT_CLI_FLAG=true
    PATH="$cc_dir/bin1:$cc_dir/backend-no:$PATH" OCTOPUS_CLAUDE_BIN="$cc_dir/wrapper" detect_claude_code_version >/dev/null 2>&1
    [[ "$SUPPORTS_EFFORT_CLI_FLAG" == "false" ]] || exit 8
    hits_after_wrap2=$(wc -l < "$cc_hits" | tr -d ' ')
    (( hits_after_wrap2 > hits_after_wrap1 )) || exit 9
    # Switching back to --effort-capable backend MUST reprobe and return true
    CLAUDE_CODE_VERSION=""
    SUPPORTS_EFFORT_CLI_FLAG=false
    PATH="$cc_dir/bin1:$cc_dir/backend-yes:$PATH" OCTOPUS_CLAUDE_BIN="$cc_dir/wrapper" detect_claude_code_version >/dev/null 2>&1
    [[ "$SUPPORTS_EFFORT_CLI_FLAG" == "true" ]] || exit 10

    # Changing effective args on OCTOPUS_CLAUDE_BIN must also reflect live capabilities
    cat > "$cc_dir/argwrap" <<'WRAP3'
#!/usr/bin/env bash
if [[ "${1:-}" == "--enable-effort" ]]; then
  echo "usage: argwrap --effort high"
else
  echo "usage: argwrap basic"
fi
WRAP3
    chmod +x "$cc_dir/argwrap"
    CLAUDE_CODE_VERSION=""
    SUPPORTS_EFFORT_CLI_FLAG=false
    PATH="$cc_dir/bin1:$PATH" OCTOPUS_CLAUDE_BIN="$cc_dir/argwrap --enable-effort" detect_claude_code_version >/dev/null 2>&1
    [[ "$SUPPORTS_EFFORT_CLI_FLAG" == "true" ]] || exit 14
    CLAUDE_CODE_VERSION=""
    SUPPORTS_EFFORT_CLI_FLAG=true
    PATH="$cc_dir/bin1:$PATH" OCTOPUS_CLAUDE_BIN="$cc_dir/argwrap --disable-effort" detect_claude_code_version >/dev/null 2>&1
    [[ "$SUPPORTS_EFFORT_CLI_FLAG" == "false" ]] || exit 15
); then
    test_pass
else
    test_fail "version cache behavior failed"
fi

test_case "bare-mode auth probe is never stale-cached and cache writes use mktemp (not .tmp.\$\$)"
bare_dir="$TEST_TMP_DIR/cc-bare-nocache"
mkdir -p "$bare_dir/bin" "$bare_dir/tmp"
bare_state="$bare_dir/auth-state"
printf 'logged_in\n' > "$bare_state"
cat > "$bare_dir/bin/claude" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  --version) echo "2.1.350 (Claude Code)" ;;
  --help) echo "usage: claude --effort high" ;;
  --bare)
    if [[ "$(cat "$BARE_STATE_FILE" 2>/dev/null || true)" == "logged_in" ]]; then
      echo "ok"
      exit 0
    else
      echo "Not logged in · Please run /login"
      exit 0
    fi
    ;;
  *) echo "ok" ;;
esac
EOF
chmod +x "$bare_dir/bin/claude"
if ! grep -Fq '.tmp.$$' "$PROJECT_ROOT/scripts/lib/providers.sh" &&
   grep -Fq 'mktemp "${_cc_cache_dir}/.octo-cc-ver.XXXXXX"' "$PROJECT_ROOT/scripts/lib/providers.sh" && (
    export TMPDIR="$bare_dir/tmp" BARE_STATE_FILE="$bare_state" OCTOPUS_HOST=claude OCTOPUS_DISABLE_BARE=0
    unset OCTOPUS_CLAUDE_BIN OCTOPUS_TEST_VERSION OCTOPUS_DISABLE_VERSION_CACHE OCTOPUS_SKIP_PROVIDER_PROBES
    source "$PROJECT_ROOT/scripts/lib/providers.sh"
    log() { :; }
    PATH="$bare_dir/bin:$PATH" detect_claude_code_version >/dev/null 2>&1
    [[ "$_BARE_OPT" == " --bare" ]] || exit 1

    # Auth state flips to logged out while claude binary is unchanged:
    # _BARE_OPT MUST update immediately instead of reading stale cache.
    printf 'logged_out\n' > "$bare_state"
    PATH="$bare_dir/bin:$PATH" detect_claude_code_version >/dev/null 2>&1
    [[ -z "$_BARE_OPT" ]] || exit 2

    # Auth state flips back to logged in -> _BARE_OPT immediately re-enables.
    printf 'logged_in\n' > "$bare_state"
    PATH="$bare_dir/bin:$PATH" detect_claude_code_version >/dev/null 2>&1
    [[ "$_BARE_OPT" == " --bare" ]] || exit 3
); then
    test_pass
else
    test_fail "bare-mode probe was stale-cached or temp file still uses .tmp.\$\$"
fi

test_case "detect_claude_code_version does not cache a failed or timed-out --help probe as negative"
helpfail_dir="$TEST_TMP_DIR/cc-help-fail"
mkdir -p "$helpfail_dir/bin" "$helpfail_dir/tmp"
helpfail_state="$helpfail_dir/help-state"
printf 'fail\n' > "$helpfail_state"
cat > "$helpfail_dir/bin/claude" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  --version) echo "2.1.350 (Claude Code)" ;;
  --help)
    if [[ "$(cat "$HELP_FAIL_STATE" 2>/dev/null || true)" == "fail" ]]; then
      exit 124
    fi
    echo "usage: claude --effort high"
    exit 0
    ;;
  *) echo "ok" ;;
esac
EOF
chmod +x "$helpfail_dir/bin/claude"
if (
    export TMPDIR="$helpfail_dir/tmp" HELP_FAIL_STATE="$helpfail_state" OCTOPUS_HOST=claude OCTOPUS_DISABLE_BARE=1
    unset OCTOPUS_CLAUDE_BIN OCTOPUS_TEST_VERSION OCTOPUS_DISABLE_VERSION_CACHE OCTOPUS_SKIP_PROVIDER_PROBES
    source "$PROJECT_ROOT/scripts/lib/providers.sh"
    log() { :; }
    # First call: --help exits 124 (simulated timeout) -> SUPPORTS_EFFORT_CLI_FLAG=false, must NOT cache as probed
    PATH="$helpfail_dir/bin:$PATH" detect_claude_code_version >/dev/null 2>&1
    [[ "$CLAUDE_CODE_VERSION" == "2.1.350" && "$SUPPORTS_EFFORT_CLI_FLAG" == "false" ]] || exit 1

    # Second call: --help now succeeds with --effort -> must re-probe and flip to true
    printf 'ok\n' > "$helpfail_state"
    CLAUDE_CODE_VERSION=""
    SUPPORTS_EFFORT_CLI_FLAG=false
    PATH="$helpfail_dir/bin:$PATH" detect_claude_code_version >/dev/null 2>&1
    [[ "$CLAUDE_CODE_VERSION" == "2.1.350" && "$SUPPORTS_EFFORT_CLI_FLAG" == "true" ]] || exit 2
); then
    test_pass
else
    test_fail "failed --help probe was wrongly cached as confirmed negative"
fi

test_case "orchestrate.sh agent-summary fast path resolves Codex session instead of creating a new run ID"
codex_sum_home="$TEST_TMP_DIR/codex-summary-home"
mkdir -p "$codex_sum_home/.claude-octopus/runs/codex-sess-999"
cat > "$codex_sum_home/.claude-octopus/runs/codex-sess-999/agents.jsonl" <<'EOF'
{"agent":"codex","status":"ok","tokens_out":123,"duration_ms":2000,"reason":"done","output_file":""}
EOF
codex_sum_out="$(env -u CLAUDE_CODE_SESSION_ID -u CLAUDE_SESSION_ID -u CLAUDE_CODE_SESSION -u OCTOPUS_RUN_ID -u OCTOPUS_SESSION_ID -u CLAUDE_PLUGIN_DATA -u CLAUDE_OCTOPUS_WORKSPACE \
    HOME="$codex_sum_home" CODEX_SESSION_ID="codex-sess-999" \
    bash "$PROJECT_ROOT/scripts/orchestrate.sh" agent-summary 2>&1 || true)"
if [[ "$codex_sum_out" == *"codex"* && "$codex_sum_out" == *"ok"* ]]; then
    test_pass
else
    test_fail "agent-summary fast path did not read Codex session ledger: ${codex_sum_out:-<empty>}"
fi

# ── 3. SEC-5 OpenRouter curl uses --config - (never leaks key in argv) ────────
test_case "execute_openrouter passes Authorization header via curl --config stdin, not argv"
or_dir="$TEST_TMP_DIR/openrouter-sec5"
mkdir -p "$or_dir/bin"
cat > "$or_dir/bin/curl" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$OR_ARGV_FILE"
cat > "$OR_STDIN_FILE"
printf '{"choices":[{"message":{"content":"ok"}}]}\n'
EOF
chmod +x "$or_dir/bin/curl"
if (
    export PATH="$or_dir/bin:$PATH"
    export OR_ARGV_FILE="$or_dir/argv.txt" OR_STDIN_FILE="$or_dir/stdin.txt"
    export "OPENROUTER_API_KEY=sk-or-v1-secret-test-token-1234567890"
    OPENROUTER_ROUTING_OVERRIDE="" PROVIDER_OPENROUTER_ROUTING_PREF=""
    source "$PROJECT_ROOT/scripts/lib/providers.sh"
    log() { :; }
    VERBOSE=false
    json_escape() { printf '%s' "$1"; }
    json_extract() { REPLY="ok"; return 0; }
    out="$(execute_openrouter "hello" coding 2)"
    [[ "$out" == "ok" ]] || exit 1
    ! grep -Fq "sk-or-v1-secret-test-token-1234567890" "$OR_ARGV_FILE" || exit 2
    grep -Fq -- "--config" "$OR_ARGV_FILE" || exit 3
    grep -Fq "Authorization: Bearer sk-or-v1-secret-test-token-1234567890" "$OR_STDIN_FILE" || exit 4
); then
    test_pass
else
    test_fail "execute_openrouter leaked API key in argv or missed --config -"
fi

# ── 4. Lazy council defaults out of source time ───────────────────────────────
test_case "sourcing council.sh defers octo_council_default_providers until council entry"
if (
    sentinel="$TEST_TMP_DIR/council-called"
    source "$PROJECT_ROOT/scripts/lib/council.sh"
    [[ "$_COUNCIL_DEFAULTS_INITIALIZED" == "false" ]] || exit 1
    [[ ",$COUNCIL_DEFAULT_PROVIDERS," == *",qwen,"* ]] || exit 2
    octo_council_default_providers() { echo "called" > "$sentinel"; printf 'claude,codex\n'; }
    _council_ensure_defaults
    [[ -f "$sentinel" && "$_COUNCIL_DEFAULTS_INITIALIZED" == "true" && "$COUNCIL_DEFAULT_PROVIDERS" == "claude,codex" ]] || exit 3
); then
    test_pass
else
    test_fail "council defaults were not lazily initialized"
fi

# ── 5. SEC-4 fail-closed get_tool_policy ──────────────────────────────────────
test_case "get_tool_policy preserves established implementation roles as full and fails closed to read_search for unknown roles"
if (
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    [[ "$(get_tool_policy "unknown-custom-role")" == "read_search" ]] || exit 1
    [[ "$(get_tool_policy "")" == "read_search" ]] || exit 2
    [[ "$(get_tool_policy "implementer")" == "full" ]] || exit 3
    [[ "$(get_tool_policy "developer")" == "full" ]] || exit 4
    [[ "$(get_tool_policy "implementer-heavy")" == "full" ]] || exit 5
    [[ "$(get_tool_policy "devops-troubleshooter")" == "full" ]] || exit 6
    [[ "$(get_tool_policy "deployment-engineer")" == "full" ]] || exit 7
    [[ "$(get_tool_policy "code-reviewer")" == "read_exec" ]] || exit 8
); then
    test_pass
else
    test_fail "get_tool_policy did not map established implementation roles or fail closed to read_search"
fi

# ── 6. Prompt-cache alignment + session-stable earned-skills nonce ────────────
test_case "apply_persona places all static prefix sections strictly before **Task:**"
if (
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    # shellcheck disable=SC2034
    DISABLE_PERSONAS=false OCTOPUS_TOOL_POLICIES=true
    get_persona_instruction() { printf 'PERSONA_STATIC_BLOCK'; }
    out="$(apply_persona researcher "MY_UNIQUE_TASK_42" false "" $'## Agent Skill Context\nSKILL_A\n\n---\n\n## Earned Project Skills\nEARNED_B\n\nSPIRAL_GUARD')"
    python3 - "$out" <<'PY'
import sys
s = sys.argv[1]
idx_policy = s.index("TOOL POLICY:")
idx_persona = s.index("PERSONA_STATIC_BLOCK")
idx_skill = s.index("## Agent Skill Context")
idx_earned = s.index("## Earned Project Skills")
idx_spiral = s.index("SPIRAL_GUARD")
idx_task = s.index("**Task:**")
idx_prompt = s.index("MY_UNIQUE_TASK_42")
assert idx_policy < idx_persona < idx_skill < idx_earned < idx_spiral < idx_task < idx_prompt, (
    idx_policy, idx_persona, idx_skill, idx_earned, idx_spiral, idx_task, idx_prompt
)
PY
); then
    test_pass
else
    test_fail "static prefix sections did not precede **Task:**"
fi

test_case "sanitize_external_content keeps earned-skills nonce session-stable while randomizing other labels"
if (
    source "$PROJECT_ROOT/scripts/lib/secure.sh"
    unset OCTOPUS_EARNED_SKILLS_NONCE
    octo_ensure_earned_skills_nonce
    [[ "${OCTOPUS_EARNED_SKILLS_NONCE}" =~ ^[0-9a-fA-F]{16,}$ ]] || exit 1
    e1="$(sanitize_external_content "skill data" "earned-skills")"
    e2="$(sanitize_external_content "skill data" "earned-skills")"
    [[ "$e1" == "$e2" ]] || exit 2
    [[ "$e1" == *"BEGIN-UNTRUSTED:earned-skills:${OCTOPUS_EARNED_SKILLS_NONCE}"* ]] || exit 3
    m1="$(sanitize_external_content "mem data" "memory")"
    m2="$(sanitize_external_content "mem data" "memory")"
    [[ "$m1" != "$m2" ]] || exit 4
    [[ "$m1" != *"${OCTOPUS_EARNED_SKILLS_NONCE}"* ]] || exit 5
); then
    test_pass
else
    test_fail "earned-skills session nonce or random non-earned nonce failed"
fi

test_case "spawn.sh eliminates redundant select_curated_agent calls in prompt assembly"
spawn_select_count="$(grep -c 'select_curated_agent "\$prompt" "\$phase"' "$PROJECT_ROOT/scripts/lib/spawn.sh" || true)"
if [[ "$spawn_select_count" -eq 1 ]]; then
    test_pass
else
    test_fail "expected 1 select_curated_agent call in spawn.sh, found $spawn_select_count"
fi

test_case "two independently backgrounded spawn_agent_capture_pid workers share byte-identical static prefix including earned-skills nonce"
nonce_ws="$TEST_TMP_DIR/spawn-nonce-ws"
mkdir -p "$nonce_ws/results" "$nonce_ws/logs" "$nonce_ws/prompts" "$nonce_ws/.octo/agents"
fake_nonce_provider="$nonce_ws/fake-provider.sh"
cat > "$fake_nonce_provider" <<'EOF'
#!/usr/bin/env bash
prompt_in="$(cat)"
if [[ "$prompt_in" == *"TASK_ALPHA_111"* ]]; then
    printf '%s' "$prompt_in" > "$NONCE_CAPTURE_DIR/alpha.prompt"
elif [[ "$prompt_in" == *"TASK_BETA_222"* ]]; then
    printf '%s' "$prompt_in" > "$NONCE_CAPTURE_DIR/beta.prompt"
fi
printf 'Substantive result.\n'
EOF
chmod +x "$fake_nonce_provider"
if (
    export WORKSPACE_DIR="$nonce_ws"
    export RESULTS_DIR="$nonce_ws/results"
    export LOGS_DIR="$nonce_ws/logs"
    export NONCE_CAPTURE_DIR="$nonce_ws/prompts"
    unset OCTOPUS_EARNED_SKILLS_NONCE
    # shellcheck disable=SC2034
    DRY_RUN=false TIMEOUT=15 OCTOPUS_PERSISTENCE_AVAILABLE=true OCTOPUS_BACKEND=api
    # shellcheck disable=SC2034
    DISABLE_PERSONAS=false OCTOPUS_TOOL_POLICIES=true OCTOPUS_PERSONA_PACKS=off
    # shellcheck disable=SC2034
    SUPPORTS_FORK_CONTEXT=false SUPPORTS_WORKTREE_HOOKS=false SUPPORTS_FAST_BASH=false
    # shellcheck disable=SC2034
    SUPPORTS_AGENT_TYPE_ROUTING=false SUPPORTS_NATIVE_AUTO_MEMORY=false SUPPORTS_FAST_OPUS=false
    # shellcheck disable=SC2034
    SUPPORTS_SUBAGENT_MODEL_FIX=true SUPPORTS_FULL_MODEL_IDS=false SUPPORTS_BG_PARTIAL_RESULTS=false
    # shellcheck disable=SC2034
    SUPPORTS_OPUS_MEDIUM_EFFORT=false SUPPORTS_EFFORT_CALLOUT=false SUPPORTS_EFFORT_REDESIGN=false
    # shellcheck disable=SC2034
    SUPPORTS_STABLE_AUTH=true SUPPORTS_AGENT_MEMORY_GC=false SUPPORTS_HOOK_LAST_MESSAGE=false
    # shellcheck disable=SC2034
    SUPPORTS_CONTINUATION=false SUPPORTS_AGENT_MODEL_OVERRIDE=false CLAUDE_TASK_ID=""
    # shellcheck disable=SC2034
    PROVIDER_ENV_ARRAY=() AVAILABLE_AGENTS="fake-api" PLUGIN_DIR="$PROJECT_ROOT" _BARE_OPT="" PID_FILE="$nonce_ws/pids.txt"
    source "$PROJECT_ROOT/scripts/lib/secure.sh"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    source "$PROJECT_ROOT/scripts/lib/spawn.sh"
    log() { :; }
    sync() { :; }
    bridge_register_task() { :; }
    octo_provider_identity_from_agent_type() { printf '%s\n' "fake"; }
    classify_task() { printf '%s\n' "standard"; }
    get_role_for_context() { printf '%s\n' "researcher"; }
    get_persona_instruction() { printf '%s' "STATIC_PERSONA_FOR_PREFIX_TEST"; }
    load_earned_skills() { printf '%s' "EARNED_SKILL_STABLE_BODY"; }
    match_routing_rule() { :; }
    load_agent_checkpoint() { :; }
    build_provider_context() { :; }
    build_provider_env() { PROVIDER_ENV_ARRAY=(); }
    enforce_context_budget() { printf '%s' "$1"; }
    is_provider_available() { return 0; }
    get_agent_model() { printf '%s\n' "fake-model"; }
    get_agent_command() { printf '%s\n' "$fake_nonce_provider"; }
    validate_agent_command() { return 0; }
    record_agent_call() { :; }
    record_agent_start() { printf '%s\n' "m-test"; }
    record_agent_complete() { :; }
    record_agent_failure() { :; }
    write_agent_status() { :; }
    update_agent_status() { :; }
    start_quota_watcher() { :; }
    stop_quota_watcher() { :; }
    classify_agent_output() { printf '%s\n' "ok:accepted"; }
    octo_prompt_byte_length() { LC_ALL=C printf '%s' "$1" | wc -c | tr -d '[:space:]'; }
    octo_dispatch_command_model() { printf '%s\n' "fake-model"; }

    pid1_file="$nonce_ws/pid1"
    pid2_file="$nonce_ws/pid2"
    spawn_agent_capture_pid "fake-api" "TASK_ALPHA_111" "nonce-task-1" "researcher" "probe" > "$pid1_file"
    spawn_agent_capture_pid "fake-api" "TASK_BETA_222" "nonce-task-2" "researcher" "probe" > "$pid2_file"

    for _ in $(seq 1 100); do
        [[ -f "$nonce_ws/prompts/alpha.prompt" && -f "$nonce_ws/prompts/beta.prompt" &&
           -f "$nonce_ws/.octo/agents/nonce-task-1.done" && -f "$nonce_ws/.octo/agents/nonce-task-2.done" ]] && break
        sleep 0.05
    done
    [[ -f "$nonce_ws/prompts/alpha.prompt" && -f "$nonce_ws/prompts/beta.prompt" ]] || exit 1
    python3 - "$nonce_ws/prompts/alpha.prompt" "$nonce_ws/prompts/beta.prompt" "${OCTOPUS_EARNED_SKILLS_NONCE:-}" <<'PY'
from pathlib import Path
import re, sys

p1 = Path(sys.argv[1]).read_bytes()
p2 = Path(sys.argv[2]).read_bytes()
env_nonce = sys.argv[3].encode()

marker = b"**Task:**"
assert marker in p1 and marker in p2, "missing **Task:** marker"
pre1, suf1 = p1.split(marker, 1)
pre2, suf2 = p2.split(marker, 1)
assert pre1 == pre2, f"static prefixes diverged!\n---1---\n{pre1!r}\n---2---\n{pre2!r}"
assert b"BEGIN-UNTRUSTED:earned-skills:" in pre1, "missing earned-skills fence in prefix"
m = re.search(rb"BEGIN-UNTRUSTED:earned-skills:([0-9a-fA-F]{16,}) -->", pre1)
assert m, f"missing valid hex nonce in prefix: {pre1!r}"
assert m.group(1) == env_nonce, (m.group(1), env_nonce)
assert b"TASK_ALPHA_111" in suf1 and b"TASK_BETA_222" in suf2 and suf1 != suf2
PY
); then
    test_pass
else
    test_fail "backgrounded spawn_agent_capture_pid workers did not share byte-identical static prefix"
fi

test_case "fleet_dispatch_begin initializes session-stable earned-skills nonce before command-substitution workers"
if (
    source "$PROJECT_ROOT/scripts/lib/secure.sh"
    source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
    unset OCTOPUS_EARNED_SKILLS_NONCE
    fleet_dispatch_begin
    [[ "${OCTOPUS_EARNED_SKILLS_NONCE:-}" =~ ^[0-9a-fA-F]{16,}$ ]] || exit 1
    w1="$(sanitize_external_content "earned" "earned-skills")"
    w2="$(sanitize_external_content "earned" "earned-skills")"
    [[ "$w1" == "$w2" ]] || exit 2
    [[ "$w1" == *"BEGIN-UNTRUSTED:earned-skills:${OCTOPUS_EARNED_SKILLS_NONCE}"* ]] || exit 3
    fleet_dispatch_end
); then
    test_pass
else
    test_fail "fleet_dispatch_begin did not initialize shared earned-skills nonce for command-substitution workers"
fi

# ── 7. L-1 multi-line PEM private key redaction ───────────────────────────────
test_case "sanitize_secrets redacts multi-line and unterminated PEM private keys"
if (
    source "$PROJECT_ROOT/scripts/lib/secure.sh"
    pem_input=$'header line\n-----BEGIN RSA PRIVATE KEY-----\nMIIEpAIBAAKCAQEAsecretline1\nsecretline2base64data\n-----END RSA PRIVATE KEY-----\nfooter line\n-----BEGIN OPENSSH PRIVATE KEY-----\nunterminatedsecretline'
    redacted="$(printf '%s\n' "$pem_input" | sanitize_secrets)"
    [[ "$redacted" == *"header line"* ]] || exit 1
    [[ "$redacted" == *"footer line"* ]] || exit 2
    [[ "$redacted" == *"[REDACTED-PRIVATE-KEY]"* ]] || exit 3
    [[ "$redacted" != *"MIIEpAIBAAKCAQEAsecretline1"* ]] || exit 4
    [[ "$redacted" != *"secretline2base64data"* ]] || exit 5
    [[ "$redacted" != *"unterminatedsecretline"* ]] || exit 6
    [[ "$redacted" != *"BEGIN RSA PRIVATE KEY"* ]] || exit 7
); then
    test_pass
else
    test_fail "multi-line PEM private key was not fully redacted"
fi

# ── 8. Cost tariffs (cache_read, cache_write, reasoning) & role-aware caps ────
test_case "Anthropic cache_read (0.1x), cache_write (1.25x), and reasoning (1.0x output) price accurately"
if (
    WORKSPACE_DIR="$TEST_TMP_DIR/cost-ws"
    mkdir -p "$WORKSPACE_DIR"
    source "$PROJECT_ROOT/scripts/lib/models.sh"
    source "$PROJECT_ROOT/scripts/lib/cost.sh"
    # shellcheck disable=SC2034
    DRY_RUN=false SUPPORTS_ACCOUNT_ENV_VARS=false
    log() { :; }
    is_api_based_provider() { return 0; }
    init_usage_tracking
    : > "${USAGE_FILE}.log"
    # claude-sonnet-5-5: input=$2.00/M, output=$10.00/M; cache-rule claude: read=0.10, write=1.25, reasoning=1.00
    # Disjoint all: 1000 in ($0.002) + 2000 cached ($0.0004) + 1000 write ($0.0025) + 500 out ($0.005) + 500 reasoning ($0.005) = $0.0149
    cid="$(record_agent_start claude-sdk claude-sonnet-5-5 x test)"
    record_agent_call claude-sdk claude-sonnet-5-5 x test reviewer 0 "$cid"
    record_agent_complete "$cid" claude-sdk claude-sonnet-5-5 "" test 5000 0 10 1000 500 2000 1000 500
    report="$(generate_usage_json)"
    jq -e --arg id "$cid" '.calls[] | select(.call_id == $id) | .cost_usd == 0.0149 and .cost_status == "actual"' >/dev/null <<< "$report"
); then
    test_pass
else
    test_fail "Anthropic cache/reasoning cost calculation mismatch"
fi

test_case "inclusive, disjoint-input/inclusive-reasoning, and ambiguous token totals normalize without double-billing"
if (
    WORKSPACE_DIR="$TEST_TMP_DIR/cost-norm-ws"
    mkdir -p "$WORKSPACE_DIR"
    source "$PROJECT_ROOT/scripts/lib/models.sh"
    source "$PROJECT_ROOT/scripts/lib/cost.sh"
    # shellcheck disable=SC2034
    DRY_RUN=false SUPPORTS_ACCOUNT_ENV_VARS=false
    log() { :; }
    is_api_based_provider() { return 0; }
    init_usage_tracking
    : > "${USAGE_FILE}.log"

    # 1. OpenAI/Codex inclusive convention:
    # 100 input (incl 20 cached), 50 output (incl 10 reasoning), 150 total on gpt-5.6-sol ($5/$30, codex 0.50/1.00/1.00)
    # Billable: 80*5 + 20*2.5 + 40*30 + 10*30 = 1950 / 1e6 = $0.001950 (NOT $0.002350)
    inc_id="$(record_agent_start codex-api gpt-5.6-sol x norm)"
    record_agent_call codex-api gpt-5.6-sol x norm reviewer 0 "$inc_id"
    record_agent_complete "$inc_id" codex-api gpt-5.6-sol "" norm 150 0 10 100 50 20 0 10

    # 2. Anthropic disjoint input + inclusive reasoning:
    # 1000 uncached + 2000 cached + 1000 write + 500 output (incl 200 reasoning) = 4500 total
    # Billable: 1000*2 + 2000*0.2 + 1000*2.5 + 300*10 + 200*10 = 9900 / 1e6 = $0.0099
    mix_id="$(record_agent_start claude-sdk claude-sonnet-5-5 x norm)"
    record_agent_call claude-sdk claude-sonnet-5-5 x norm reviewer 0 "$mix_id"
    record_agent_complete "$mix_id" claude-sdk claude-sonnet-5-5 "" norm 4500 0 10 1000 500 2000 1000 200

    # 3. Ambiguous / inconsistent total (165 matches neither convention)
    bad_id="$(record_agent_start codex-api gpt-5.6-sol x norm)"
    record_agent_call codex-api gpt-5.6-sol x norm reviewer 0 "$bad_id"
    record_agent_complete "$bad_id" codex-api gpt-5.6-sol "" norm 165 0 10 100 50 20 0 10

    # 4. Negative subtraction in inclusive total (120 cached > 100 input)
    neg_id="$(record_agent_start codex-api gpt-5.6-sol x norm)"
    record_agent_call codex-api gpt-5.6-sol x norm reviewer 0 "$neg_id"
    record_agent_complete "$neg_id" codex-api gpt-5.6-sol "" norm 150 0 10 100 50 120 0 0

    # 5. Genuinely ambiguous (cached == reasoning == 10, total == 160 matches both mixed conventions)
    amb_id="$(record_agent_start codex-api gpt-5.6-sol x norm)"
    record_agent_call codex-api gpt-5.6-sol x norm reviewer 0 "$amb_id"
    record_agent_complete "$amb_id" codex-api gpt-5.6-sol "" norm 160 0 10 100 50 10 0 10

    # 6. Missing actual_tokens with special components present -> preserve native counts, do NOT overwrite with estimates
    miss_id="$(record_agent_start codex-api gpt-5.6-sol "prompt with many tokens for start measurement" norm)"
    record_agent_call codex-api gpt-5.6-sol "prompt with many tokens for start measurement" norm reviewer 0 "$miss_id"
    record_agent_complete "$miss_id" codex-api gpt-5.6-sol "some output text that must not overwrite native_output" norm "" 0 10 100 50 20 0 10

    # 7. Zero actual_tokens with special components present -> preserve native counts, unresolved cost
    zero_id="$(record_agent_start codex-api gpt-5.6-sol "prompt" norm)"
    record_agent_call codex-api gpt-5.6-sol "prompt" norm reviewer 0 "$zero_id"
    record_agent_complete "$zero_id" codex-api gpt-5.6-sol "" norm 0 0 10 100 50 20 0 10

    report="$(generate_usage_json)"
    jq -e --arg id "$inc_id" '
        .calls[] | select(.call_id == $id) |
        .input_tokens == 100 and .cached_input_tokens == 20 and
        .output_tokens == 50 and .reasoning_tokens == 10 and .total_tokens == 150 and
        .cost_usd == 0.00195 and .cost_status == "actual"
    ' >/dev/null <<< "$report" || exit 1
    jq -e --arg id "$mix_id" '
        .calls[] | select(.call_id == $id) |
        .input_tokens == 1000 and .cached_input_tokens == 2000 and .cache_write_tokens == 1000 and
        .output_tokens == 500 and .reasoning_tokens == 200 and .total_tokens == 4500 and
        .cost_usd == 0.0099 and .cost_status == "actual"
    ' >/dev/null <<< "$report" || exit 2
    jq -e --arg id "$bad_id" '
        .calls[] | select(.call_id == $id) |
        .input_tokens == 100 and .output_tokens == 50 and
        .cost_usd == null and .cost_status == "unknown-cache-tariff"
    ' >/dev/null <<< "$report" || exit 3
    jq -e --arg id "$neg_id" '
        .calls[] | select(.call_id == $id) |
        .cost_usd == null and .cost_status == "unknown-cache-tariff"
    ' >/dev/null <<< "$report" || exit 4
    jq -e --arg id "$amb_id" '
        .calls[] | select(.call_id == $id) |
        .cost_usd == null and .cost_status == "unknown-cache-tariff"
    ' >/dev/null <<< "$report" || exit 5
    jq -e --arg id "$miss_id" '
        .calls[] | select(.call_id == $id) |
        .input_tokens == 100 and .output_tokens == 50 and
        .cached_input_tokens == 20 and .reasoning_tokens == 10 and
        .cost_usd == null and .cost_status == "unknown-cache-tariff"
    ' >/dev/null <<< "$report" || exit 6
    jq -e --arg id "$zero_id" '
        .calls[] | select(.call_id == $id) |
        .input_tokens == 100 and .output_tokens == 50 and
        .cached_input_tokens == 20 and .reasoning_tokens == 10 and
        .cost_usd == null and .cost_status == "unknown-cache-tariff"
    ' >/dev/null <<< "$report" || exit 7
); then
    test_pass
else
    test_fail "inclusive/disjoint/ambiguous token normalization failed"
fi

test_case "272,000-token request-size threshold counts separately reported cached input at 271999, 272000, 272001, and 273000"
if (
    WORKSPACE_DIR="$TEST_TMP_DIR/cost-thresh-ws"
    mkdir -p "$WORKSPACE_DIR"
    source "$PROJECT_ROOT/scripts/lib/models.sh"
    source "$PROJECT_ROOT/scripts/lib/cost.sh"
    # shellcheck disable=SC2034
    DRY_RUN=false SUPPORTS_ACCOUNT_ENV_VARS=false
    log() { :; }
    is_api_based_provider() { return 0; }
    init_usage_tracking
    : > "${USAGE_FILE}.log"

    # gpt-5.6-sol: base $5/$30, >272000 -> 2x input ($10), 1.5x output ($45), codex cache_read=0.50
    # Below threshold (271,999 = 268,999 uncached + 3,000 cached; + 1,000 output = 272,999 total)
    id_below="$(record_agent_start codex-api gpt-5.6-sol x thresh)"
    record_agent_call codex-api gpt-5.6-sol x thresh reviewer 0 "$id_below"
    record_agent_complete "$id_below" codex-api gpt-5.6-sol "" thresh 272999 0 10 268999 1000 3000 0 0

    # At threshold (272,000 = 269,000 uncached + 3,000 cached; + 1,000 output = 273,000 total)
    id_at="$(record_agent_start codex-api gpt-5.6-sol x thresh)"
    record_agent_call codex-api gpt-5.6-sol x thresh reviewer 0 "$id_at"
    record_agent_complete "$id_at" codex-api gpt-5.6-sol "" thresh 273000 0 10 269000 1000 3000 0 0

    # Above threshold (272,001 = 269,001 uncached + 3,000 cached; + 1,000 output = 273,001 total)
    id_above="$(record_agent_start codex-api gpt-5.6-sol x thresh)"
    record_agent_call codex-api gpt-5.6-sol x thresh reviewer 0 "$id_above"
    record_agent_complete "$id_above" codex-api gpt-5.6-sol "" thresh 273001 0 10 269001 1000 3000 0 0

    # 270,000 uncached + 3,000 cached = 273,000 > 272,000 (+ 1,000 output = 274,000 total)
    id_273k="$(record_agent_start codex-api gpt-5.6-sol x thresh)"
    record_agent_call codex-api gpt-5.6-sol x thresh reviewer 0 "$id_273k"
    record_agent_complete "$id_273k" codex-api gpt-5.6-sol "" thresh 274000 0 10 270000 1000 3000 0 0

    report="$(generate_usage_json)"
    jq -e --arg id "$id_below" '.calls[] | select(.call_id == $id) | .cost_usd == 1.382495 and .cost_status == "actual"' >/dev/null <<< "$report" || exit 1
    jq -e --arg id "$id_at" '.calls[] | select(.call_id == $id) | .cost_usd == 1.3825 and .cost_status == "actual"' >/dev/null <<< "$report" || exit 2
    jq -e --arg id "$id_above" '.calls[] | select(.call_id == $id) | .cost_usd == 2.75001 and .cost_status == "actual"' >/dev/null <<< "$report" || exit 3
    jq -e --arg id "$id_273k" '.calls[] | select(.call_id == $id) | .cost_usd == 2.76 and .cost_status == "actual"' >/dev/null <<< "$report" || exit 4
); then
    test_pass
else
    test_fail "request-size threshold pricing with separately reported cached input failed"
fi

test_case "role-aware pre-call output token caps avoid 2x overestimate for review and implementer roles"
if (
    WORKSPACE_DIR="$TEST_TMP_DIR/cost-caps"
    source "$PROJECT_ROOT/scripts/lib/cost.sh"
    # Reviewer on 20,000 input tokens: capped at min(20000/2, 4096) = 4096
    [[ "$(octo_estimate_output_tokens 20000 reviewer)" == "4096" ]] || exit 1
    # Researcher on 2,000 input tokens: min(2000/2, 4096) = 1000
    [[ "$(octo_estimate_output_tokens 2000 researcher)" == "1000" ]] || exit 2
    # Implementer on 20,000 input tokens: capped at min(20000, 8192) = 8192
    [[ "$(octo_estimate_output_tokens 20000 implementer)" == "8192" ]] || exit 3
    # Implementer on 4,000 input tokens: min(4000, 8192) = 4000
    [[ "$(octo_estimate_output_tokens 4000 implementer)" == "4000" ]] || exit 4
); then
    test_pass
else
    test_fail "role-aware output token cap mismatch"
fi

# ── 9. Parallel stagger default and wave git cache ────────────────────────────
test_case "parallel.sh reduces fan_out stagger to configurable 0.05s and caches wave git metadata"
if grep -Fq 'sleep "${OCTOPUS_FAN_OUT_STAGGER:-0.05}"' "$PROJECT_ROOT/scripts/lib/parallel.sh" &&
   grep -Fq '_parallel_prime_git_cache' "$PROJECT_ROOT/scripts/lib/parallel.sh" &&
   grep -Fq '_OCTO_WAVE_GIT_SOURCE_ROOT' "$PROJECT_ROOT/scripts/lib/spawn.sh"; then
    test_pass
else
    test_fail "parallel.sh stagger or wave git cache missing"
fi

test_case "record_agent_start generates unique metrics IDs across subshells even when RANDOM seed repeats"
if (
    WORKSPACE_DIR="$TEST_TMP_DIR/cost-uid-ws"
    mkdir -p "$WORKSPACE_DIR"
    source "$PROJECT_ROOT/scripts/lib/cost.sh"
    # shellcheck disable=SC2034
    DRY_RUN=false
    RANDOM=42
    id1="$(record_agent_start codex-api gpt-5.6-sol x uid)"
    RANDOM=42
    id2="$(record_agent_start codex-api gpt-5.6-sol x uid)"
    RANDOM=42
    id3="$(record_agent_start codex-api gpt-5.6-sol x uid)"
    [[ -n "$id1" && "$id1" != "$id2" && "$id2" != "$id3" && "$id1" != "$id3" ]]
); then
    test_pass
else
    test_fail "record_agent_start produced duplicate metrics IDs with repeated RANDOM seed"
fi

test_case "parallel_execute refreshes wave git metadata across MAX_PARALLEL=1 batches after commits/dirty changes"
pgit_dir="$TEST_TMP_DIR/parallel-git-refresh"
pgit_repo="$pgit_dir/repo"
pgit_ws="$pgit_dir/ws"
pgit_obs="$pgit_dir/obs"
mkdir -p "$pgit_repo" "$pgit_ws/results" "$pgit_ws/.octo/agents" "$pgit_obs"
(
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    git -C "$pgit_repo" init -q
    git -C "$pgit_repo" config user.email "test@example.com"
    git -C "$pgit_repo" config user.name "Test User"
    git -C "$pgit_repo" config commit.gpgsign false
    git -C "$pgit_repo" config core.hooksPath /dev/null
    printf 'v1\n' > "$pgit_repo/file.txt"
    git -C "$pgit_repo" add file.txt
    git -C "$pgit_repo" commit -q -m "initial"
)
sha1="$(GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -C "$pgit_repo" rev-parse HEAD)"
cat > "$pgit_dir/tasks.json" <<'EOF'
{
  "tasks": [
    {"id": "batch1", "agent": "codex", "prompt": "commit and dirty repo"},
    {"id": "batch2", "agent": "codex", "prompt": "observe updated git metadata"}
  ]
}
EOF
if (
    export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
    export WORKSPACE_DIR="$pgit_ws"
    export RESULTS_DIR="$pgit_ws/results"
    export OCTOPUS_PROJECT_DIR="$pgit_repo"
    export OCTOPUS_PARALLEL_POLL_INTERVAL=0.05
    export OCTOPUS_PARALLEL_REPORT_FILE="$pgit_dir/report.json"
    export MAX_PARALLEL=1
    # shellcheck disable=SC2034
    DRY_RUN=false SUPPORTS_DISABLE_CRON_ENV=false AVAILABLE_AGENTS="codex"
    source "$PROJECT_ROOT/scripts/lib/parallel.sh"
    log() { :; }
    aggregate_results() { return 0; }
    spawn_agent_capture_pid() {
        local agent="$1" _prompt="$2" task_id="$3"
        (
            printf '%s|%s\n' "${_OCTO_WAVE_GIT_SHA:-}" "${_OCTO_WAVE_GIT_DIRTY_STATE:-}" > "$pgit_obs/${task_id}.obs"
            if [[ "$task_id" == "batch1" ]]; then
                printf 'v2\n' > "$pgit_repo/file.txt"
                git -C "$pgit_repo" add file.txt
                git -C "$pgit_repo" commit -q -m "worker1 commit"
                printf 'untracked\n' > "$pgit_repo/dirty.txt"
            fi
            printf '# Result %s\n' "$task_id" > "$RESULTS_DIR/${agent}-${task_id}.md"
            printf '0' > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
        ) &
        printf '%s\n' "$!"
    }
    parallel_execute "$pgit_dir/tasks.json" >/dev/null 2>&1
    sha2="$(git -C "$pgit_repo" rev-parse HEAD)"
    [[ "$sha1" != "$sha2" ]] || exit 1
    [[ "$(cat "$pgit_obs/batch1.obs")" == "${sha1}|clean" ]] || exit 2
    [[ "$(cat "$pgit_obs/batch2.obs")" == "${sha2}|dirty" ]] || exit 3
); then
    test_pass
else
    test_fail "parallel_execute served stale git SHA or dirty state across MAX_PARALLEL=1 batches"
fi

# ── 10. CI & supply-chain hardening ───────────────────────────────────────────
test_case "CI workflows pin all actions to 40-char SHAs and set persist-credentials: false in claude-octopus.yml"
if python3 - "$PROJECT_ROOT" <<'PY' &&
from pathlib import Path
import re, sys

root = Path(sys.argv[1])
sha_re = re.compile(r'uses:\s*actions/[\w-]+@([0-9a-f]{40})\b')
any_action_re = re.compile(r'uses:\s*actions/[\w-]+@\S+')

for wf_name in ('.github/workflows/test.yml', '.github/workflows/claude-octopus.yml'):
    text = (root / wf_name).read_text(encoding='utf-8')
    all_uses = any_action_re.findall(text)
    sha_uses = sha_re.findall(text)
    assert all_uses and len(all_uses) == len(sha_uses), (wf_name, all_uses)

co = (root / '.github/workflows/claude-octopus.yml').read_text(encoding='utf-8')
checkouts = re.findall(r'uses:\s*actions/checkout@[0-9a-f]{40}.*?(?=\n      - name:|\Z)', co, re.S)
assert len(checkouts) == 3, len(checkouts)
assert all('persist-credentials: false' in block for block in checkouts), checkouts
assert '~/.claude-octopus/' not in co, 'raw ~/.claude-octopus/ upload path still present'

test_wf = (root / '.github/workflows/test.yml').read_text(encoding='utf-8')
assert 'if ! command -v shellcheck >/dev/null 2>&1; then' in test_wf
assert "if: matrix.os == 'ubuntu-latest'" in test_wf

makefile = (root / 'Makefile').read_text(encoding='utf-8')
assert 'OCTO_TEST_JOBS ?=' in makefile
assert 'npm --prefix mcp-server ci --ignore-scripts --no-audit --no-fund' in makefile
assert (root / 'mcp-server' / 'package-lock.json').is_file()
PY
   [[ -z "$(git -C "$PROJECT_ROOT" ls-files -- mcp-server/node_modules)" ]]; then
    test_pass
else
    test_fail "CI or supply-chain hardening assertion failed"
fi

test_summary
