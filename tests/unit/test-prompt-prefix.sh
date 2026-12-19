#!/usr/bin/env bash
# Unit tests for Cache-Aligned Prefix Stabilization (scripts/lib/prompt-prefix.sh)
# and its integration with scripts/lib/spawn.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "cache-aligned prompt prefix stabilization"

PREFIX_LIB="$PROJECT_ROOT/scripts/lib/prompt-prefix.sh"
SPAWN_LIB="$PROJECT_ROOT/scripts/lib/spawn.sh"

# ── 1. Syntax, source-guard, and Bash 3.2 compatibility ──────────────────────

test_case "prompt-prefix.sh and spawn.sh pass bash -n syntax check"
if bash -n "$PREFIX_LIB" && bash -n "$SPAWN_LIB"; then
    test_pass
else
    test_fail "bash -n reported syntax errors"
fi

test_case "prompt-prefix.sh is Bash 3.2 compatible (no declare -A, mapfile, readarray, local -n)"
if ! grep -v '^[[:space:]]*#' "$PREFIX_LIB" | grep -Eq 'declare[[:space:]]+-A|mapfile|readarray|local[[:space:]]+-n'; then
    test_pass
else
    test_fail "found Bash 4+ construct in prompt-prefix.sh"
fi

test_case "prompt-prefix.sh is source-guarded for safe double-sourcing"
if (
    source "$PREFIX_LIB"
    [[ "${_OCTO_PROMPT_PREFIX_LOADED:-}" == "1" ]] || exit 1
    source "$PREFIX_LIB"
    declare -F octo_prompt_build_cache_aligned >/dev/null &&
    declare -F octo_prompt_prefix_fingerprint >/dev/null &&
    declare -F octo_prompt_sort_sections >/dev/null
); then
    test_pass
else
    test_fail "source guard or function exports failed"
fi

test_case "spawn.sh stays within <= 2750 line budget"
spawn_lines="$(wc -l < "$SPAWN_LIB" | tr -d '[:space:]')"
if [[ "$spawn_lines" -le 2750 ]]; then
    test_pass
else
    test_fail "spawn.sh has $spawn_lines lines (budget <= 2750)"
fi

# ── 2. Deterministic section sorting ─────────────────────────────────────────

test_case "octo_prompt_sort_sections emits identical output regardless of input order"
if (
    source "$PREFIX_LIB"
    out_a="$(octo_prompt_sort_sections \
        "zebra=Last section=with=equals" \
        "alpha=First line"$'\n'"Second line" \
        "middle=Middle body" \
        "empty_ignored=")"
    out_b="$(octo_prompt_sort_sections \
        "middle=Middle body" \
        "empty_ignored=" \
        "zebra=Last section=with=equals" \
        "alpha=First line"$'\n'"Second line")"
    [[ "$out_a" == "$out_b" ]] || exit 1
    [[ "$out_a" != *"empty_ignored"* ]] || exit 2
    [[ "$out_a" == *"Last section=with=equals"* ]] || exit 3
    python3 - "$out_a" <<'PY'
import sys
s = sys.argv[1]
ia = s.index("### alpha\nFirst line\nSecond line")
im = s.index("### middle\nMiddle body")
iz = s.index("### zebra\nLast section=with=equals")
assert ia < im < iz, (ia, im, iz)
PY
); then
    test_pass
else
    test_fail "octo_prompt_sort_sections was not deterministic across orderings"
fi

test_case "octo_prompt_sort_sections preserves explicit markdown headings"
if (
    source "$PREFIX_LIB"
    out="$(octo_prompt_sort_sections \
        "## Search Guidelines=Stop after 3 searches" \
        "## Agent Skill Context=Skill contract" \
        "## Earned Project Skills=Learned rule")"
    python3 - "$out" <<'PY'
import sys
s = sys.argv[1]
i1 = s.index("## Agent Skill Context\nSkill contract")
i2 = s.index("## Earned Project Skills\nLearned rule")
i3 = s.index("## Search Guidelines\nStop after 3 searches")
assert "### ##" not in s, "must not double-prefix markdown headings"
assert i1 < i2 < i3, (i1, i2, i3)
PY
); then
    test_pass
else
    test_fail "octo_prompt_sort_sections mishandled markdown heading keys"
fi

# ── 3. Identical stable prefix & fingerprint across varying dynamic context ──

test_case "identical stable prefix and SHA-256 fingerprint across varying timestamps, sessions, runs, providers, and tasks"
if (
    source "$PREFIX_LIB"
    p1="$(octo_prompt_build_cache_aligned \
        --persona "You are a senior systems reviewer." \
        --instructions "Audit concurrency, error paths, and security boundaries." \
        --guidelines "Cite exact file paths and line numbers." \
        --static-section "z_contract=Contract Z details" \
        --static-section "a_contract=Contract A details" \
        --timestamp "2026-01-15T08:30:00Z" \
        --session-id "sess-alpha-001" \
        --run-id "run-1001" \
        --provider-status "claude:available,codex:available,gemini:degraded" \
        --dynamic-section "## Previous Attempt Context=partial attempt 1" \
        --task "Review scripts/lib/auth.sh")"

    p2="$(octo_prompt_build_cache_aligned \
        --persona "You are a senior systems reviewer." \
        --instructions "Audit concurrency, error paths, and security boundaries." \
        --guidelines "Cite exact file paths and line numbers." \
        --static-section "a_contract=Contract A details" \
        --static-section "z_contract=Contract Z details" \
        --timestamp "2026-12-19T23:59:59Z" \
        --session-id "sess-omega-999" \
        --run-id "run-9999" \
        --provider-status "claude:available,codex:circuit-open" \
        --dynamic-section "## Previous Attempt Context=completely different recovery state" \
        --task "Review scripts/lib/dispatch.sh")"

    [[ "$p1" != "$p2" ]] || exit 1

    pre1="$(octo_prompt_extract_prefix "$p1")"
    pre2="$(octo_prompt_extract_prefix "$p2")"
    [[ "$pre1" == "$pre2" ]] || exit 2

    fp1="$(octo_prompt_prefix_fingerprint "$p1")"
    fp2="$(octo_prompt_prefix_fingerprint "$p2")"
    fp1_stdin="$(printf '%s' "$p1" | octo_prompt_prefix_fingerprint)"
    fp_prefix_only="$(octo_prompt_prefix_fingerprint "$pre1")"

    [[ "$fp1" =~ ^[0-9a-f]{64}$ ]] || exit 3
    [[ "$fp1" == "$fp2" ]] || exit 4
    [[ "$fp1" == "$fp1_stdin" ]] || exit 5
    [[ "$fp1" == "$fp_prefix_only" ]] || exit 6

    # Changing any static prefix field MUST change the fingerprint
    p3="$(octo_prompt_build_cache_aligned \
        --persona "You are a frontend accessibility reviewer." \
        --instructions "Audit concurrency, error paths, and security boundaries." \
        --guidelines "Cite exact file paths and line numbers." \
        --static-section "a_contract=Contract A details" \
        --static-section "z_contract=Contract Z details" \
        --timestamp "2026-01-15T08:30:00Z" \
        --session-id "sess-alpha-001" \
        --run-id "run-1001" \
        --provider-status "claude:available,codex:available,gemini:degraded" \
        --task "Review scripts/lib/auth.sh")"
    fp3="$(octo_prompt_prefix_fingerprint "$p3")"
    [[ "$fp3" =~ ^[0-9a-f]{64}$ ]] || exit 7
    [[ "$fp3" != "$fp1" ]] || exit 8
); then
    test_pass
else
    test_fail "prefix stability or fingerprint invariant failed"
fi

# ── 4. Ordering invariant: ## Current Context strictly after stable prefix ───

test_case "## Current Context and all variable metadata strictly follow persona, instructions, guidelines, and sorted static sections"
if (
    source "$PREFIX_LIB"
    prompt="$(octo_prompt_build_cache_aligned \
        --persona "PERSONA_DEFINITION_BLOCK" \
        --instructions "SKILL_ROLE_INSTRUCTIONS_BLOCK" \
        --guidelines "STATIC_GUIDELINES_BLOCK" \
        --static-section "beta_ctx=BETA_STATIC" \
        --static-section "alpha_ctx=ALPHA_STATIC" \
        --timestamp "2026-12-19T22:15:00Z" \
        --session-id "sess-order-check" \
        --run-id "run-order-check" \
        --provider-status "codex:ok,gemini:ok" \
        --dynamic-section "## File Heuristics=dynamic-file.sh" \
        --task "DYNAMIC_TASK_PAYLOAD")"

    python3 - "$prompt" <<'PY'
import sys
s = sys.argv[1]
positions = [
    ("persona", s.index("PERSONA_DEFINITION_BLOCK")),
    ("instructions", s.index("SKILL_ROLE_INSTRUCTIONS_BLOCK")),
    ("guidelines", s.index("STATIC_GUIDELINES_BLOCK")),
    ("alpha_ctx", s.index("### alpha_ctx\nALPHA_STATIC")),
    ("beta_ctx", s.index("### beta_ctx\nBETA_STATIC")),
    ("delimiter", s.index("## Current Context")),
    ("task_marker", s.index("**Task:**")),
    ("task_body", s.index("DYNAMIC_TASK_PAYLOAD")),
    ("timestamp", s.index("- Timestamp: 2026-12-19T22:15:00Z")),
    ("session_id", s.index("- Session ID: sess-order-check")),
    ("run_id", s.index("- Run ID: run-order-check")),
    ("provider_status", s.index("- Provider Status: codex:ok,gemini:ok")),
    ("heuristics", s.index("## File Heuristics\ndynamic-file.sh")),
]
for (n1, p1), (n2, p2) in zip(positions, positions[1:]):
    assert p1 < p2, f"expected {n1} ({p1}) < {n2} ({p2})"
PY
); then
    test_pass
else
    test_fail "prompt section ordering violated cache-aligned layout"
fi

# ── 5. Live spawn.sh integration ─────────────────────────────────────────────

test_case "spawn.sh places stable persona/instructions before ## Current Context and stabilizes prefix fingerprint across varying session/run/provider state"
spawn_ws="$TEST_TMP_DIR/spawn-prefix-ws"
mkdir -p "$spawn_ws/results" "$spawn_ws/logs" "$spawn_ws/prompts" "$spawn_ws/.octo/agents"
fake_provider="$spawn_ws/fake-provider.sh"
cat > "$fake_provider" <<'EOF'
#!/usr/bin/env bash
prompt_in="$(cat)"
if [[ "$prompt_in" == *"LIVE_TASK_ONE"* ]]; then
    printf '%s' "$prompt_in" > "$PREFIX_CAPTURE_DIR/one.prompt"
elif [[ "$prompt_in" == *"LIVE_TASK_TWO"* ]]; then
    printf '%s' "$prompt_in" > "$PREFIX_CAPTURE_DIR/two.prompt"
fi
printf 'Substantive provider output.\n'
EOF
chmod +x "$fake_provider"

if (
    export WORKSPACE_DIR="$spawn_ws"
    export RESULTS_DIR="$spawn_ws/results"
    export LOGS_DIR="$spawn_ws/logs"
    export PREFIX_CAPTURE_DIR="$spawn_ws/prompts"
    unset OCTOPUS_EARNED_SKILLS_NONCE

    # shellcheck disable=SC2034
    DRY_RUN=false TIMEOUT=15 OCTOPUS_PERSISTENCE_AVAILABLE=true OCTOPUS_BACKEND=api
    # shellcheck disable=SC2034
    DISABLE_PERSONAS=false OCTOPUS_TOOL_POLICIES=true OCTOPUS_PERSONA_PACKS=off
    # shellcheck disable=SC2034
    SUPPORTS_FORK_CONTEXT=false SUPPORTS_WORKTREE_HOOKS=false SUPPORTS_FAST_BASH=false
    # shellcheck disable=SC2034
    SUPPORTS_AGENT_TYPE_ROUTING=true SUPPORTS_NATIVE_AUTO_MEMORY=false SUPPORTS_FAST_OPUS=false
    # shellcheck disable=SC2034
    SUPPORTS_SUBAGENT_MODEL_FIX=true SUPPORTS_FULL_MODEL_IDS=false SUPPORTS_BG_PARTIAL_RESULTS=false
    # shellcheck disable=SC2034
    SUPPORTS_OPUS_MEDIUM_EFFORT=false SUPPORTS_EFFORT_CALLOUT=false SUPPORTS_EFFORT_REDESIGN=false
    # shellcheck disable=SC2034
    SUPPORTS_STABLE_AUTH=true SUPPORTS_AGENT_MEMORY_GC=false SUPPORTS_HOOK_LAST_MESSAGE=false
    # shellcheck disable=SC2034
    SUPPORTS_CONTINUATION=false SUPPORTS_AGENT_MODEL_OVERRIDE=false CLAUDE_TASK_ID=""
    # shellcheck disable=SC2034
    PROVIDER_ENV_ARRAY=() PLUGIN_DIR="$PROJECT_ROOT" _BARE_OPT="" PID_FILE="$spawn_ws/pids.txt"

    source "$PROJECT_ROOT/scripts/lib/secure.sh"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    source "$PROJECT_ROOT/scripts/lib/spawn.sh"

    log() { :; }
    sync() { :; }
    bridge_register_task() { :; }
    octo_provider_identity_from_agent_type() { printf '%s\n' "fake"; }
    classify_task() { printf '%s\n' "standard"; }
    get_role_for_context() { printf '%s\n' "researcher"; }
    select_curated_agent() { printf '%s\n' "security-auditor"; }
    build_skill_context() { printf '%s' "STATIC_SKILL_INSTRUCTIONS_V1"; }
    get_agent_memory() { printf '%s\n' "none"; }
    get_agent_permission_mode() { printf '%s\n' "default"; }
    get_persona_instruction() { printf '%s' "STATIC_PERSONA_DEFINITION_V1"; }
    load_earned_skills() { printf '%s' "STATIC_EARNED_SKILL_V1"; }
    match_routing_rule() { :; }
    load_agent_checkpoint() { :; }
    build_provider_context() { printf '%s' "Provider history run=${OCTOPUS_RUN_ID:-none}"; }
    build_provider_env() { PROVIDER_ENV_ARRAY=(); }
    enforce_context_budget() { printf '%s' "$1"; }
    is_provider_available() { return 0; }
    get_agent_model() { printf '%s\n' "fake-model"; }
    get_agent_command() { printf '%s\n' "$fake_provider"; }
    validate_agent_command() { return 0; }
    record_agent_call() { :; }
    record_agent_start() { printf '%s\n' "m-prefix"; }
    record_agent_complete() { :; }
    record_agent_failure() { :; }
    write_agent_status() { :; }
    update_agent_status() { :; }
    start_quota_watcher() { :; }
    stop_quota_watcher() { :; }
    classify_agent_output() { printf '%s\n' "ok:accepted"; }
    octo_prompt_byte_length() { LC_ALL=C printf '%s' "$1" | wc -c | tr -d '[:space:]'; }
    octo_dispatch_command_model() { printf '%s\n' "fake-model"; }

    # Initialize session-stable earned-skills nonce before spawning
    octo_ensure_earned_skills_nonce >/dev/null

    # Spawn 1 with session/run/provider set A
    OCTOPUS_SESSION_ID="sess-spawn-A" OCTOPUS_RUN_ID="run-spawn-A" AVAILABLE_AGENTS="codex gemini" \
        spawn_agent_capture_pid "fake-api" "LIVE_TASK_ONE" "prefix-task-1" "researcher" "probe" > "$spawn_ws/pid1"

    # Spawn 2 with different session/run/provider set B
    OCTOPUS_SESSION_ID="sess-spawn-B" OCTOPUS_RUN_ID="run-spawn-B" AVAILABLE_AGENTS="claude" \
        spawn_agent_capture_pid "fake-api" "LIVE_TASK_TWO" "prefix-task-2" "researcher" "probe" > "$spawn_ws/pid2"

    for _ in $(seq 1 100); do
        [[ -f "$spawn_ws/prompts/one.prompt" && -f "$spawn_ws/prompts/two.prompt" &&
           -f "$spawn_ws/.octo/agents/prefix-task-1.done" && -f "$spawn_ws/.octo/agents/prefix-task-2.done" ]] && break
        sleep 0.05
    done

    [[ -f "$spawn_ws/prompts/one.prompt" && -f "$spawn_ws/prompts/two.prompt" ]] || exit 1

    p1="$(cat "$spawn_ws/prompts/one.prompt")"
    p2="$(cat "$spawn_ws/prompts/two.prompt")"

    pre1="$(octo_prompt_extract_prefix "$p1")"
    pre2="$(octo_prompt_extract_prefix "$p2")"
    [[ "$pre1" == "$pre2" ]] || exit 2

    fp1="$(octo_prompt_prefix_fingerprint "$p1")"
    fp2="$(octo_prompt_prefix_fingerprint "$p2")"
    [[ "$fp1" =~ ^[0-9a-f]{64}$ && "$fp1" == "$fp2" ]] || exit 3

    python3 - "$spawn_ws/prompts/one.prompt" "$spawn_ws/prompts/two.prompt" <<'PY'
from pathlib import Path
import sys

p1 = Path(sys.argv[1]).read_text()
p2 = Path(sys.argv[2]).read_text()

for label, text, sess, run_id, prov, task in [
    ("p1", p1, "sess-spawn-A", "run-spawn-A", "codex gemini", "LIVE_TASK_ONE"),
    ("p2", p2, "sess-spawn-B", "run-spawn-B", "claude", "LIVE_TASK_TWO"),
]:
    idx_policy = text.index("TOOL POLICY:")
    idx_persona = text.index("STATIC_PERSONA_DEFINITION_V1")
    idx_skill = text.index("## Agent Skill Context\nSTATIC_SKILL_INSTRUCTIONS_V1")
    idx_earned = text.index("## Earned Project Skills")
    idx_spiral = text.index("## Search Guidelines")
    idx_ctx = text.index("## Current Context")
    idx_task_hdr = text.index("**Task:**")
    idx_task = text.index(task)
    idx_ts = text.index("- Timestamp: ")
    idx_sess = text.index(f"- Session ID: {sess}")
    idx_run = text.index(f"- Run ID: {run_id}")
    idx_prov = text.index(f"- Provider Status: {prov}")
    idx_hist = text.index(f"Provider history run={run_id}")
    order = [
        idx_policy, idx_persona, idx_skill, idx_earned, idx_spiral,
        idx_ctx, idx_task_hdr, idx_task, idx_ts, idx_sess, idx_run, idx_prov, idx_hist,
    ]
    assert order == sorted(order), f"{label} ordering mismatch: {order}"

# Also ensure prefix before **Task:** is byte-identical
assert p1.split("**Task:**", 1)[0] == p2.split("**Task:**", 1)[0]
PY
); then
    test_pass
else
    test_fail "spawn.sh live prompt assembly did not preserve stable prefix before ## Current Context"
fi

test_summary
