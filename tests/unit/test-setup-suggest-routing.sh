#!/usr/bin/env bash
set -euo pipefail

suite_path=${BASH_SOURCE[0]}
orig_pwd=$(pwd -P)
case $suite_path in
    /*) ;;
    *) suite_path=$orig_pwd/$suite_path ;;
esac
SUITE_DIR=$(CDPATH='' cd -P -- "${suite_path%/*}" && pwd -P)

# shellcheck source=tests/helpers/c3b-group-supervisor.sh
source "$SUITE_DIR/../helpers/c3b-group-supervisor.sh"

if [[ ${1:-} != --group ]]; then
    c3b_run_groups "$suite_path" \
        setup-suggest-routing \
        orchestrate-cwd-routing
    exit
fi

c3b_enter_group "$@"
group_name=$2
shift 3

case $group_name in
setup-suggest-routing)
# Tests that a completed /octo:setup opts the user into suggest-mode routing.
#
# Contract (oco-9yj): Octopus stays dormant on install (#898). Completing
# /octo:setup is an explicit act that implies consent to SUGGESTIONS only.
# Execution (invoke) is never enabled automatically, and an explicit user
# preference is never overwritten.
set -euo pipefail

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Setup opts into suggest-mode routing"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }
check() {
    local name="$1" expected="$2" actual="$3"
    test_case "$name"
    if [[ "$expected" == "$actual" ]]; then
        test_pass
    else
        test_fail "Expected: $expected | Actual: $actual"
    fi
}

LIB="$PROJECT_ROOT/scripts/lib/user-config.sh"
SESSION_HOOK="$PROJECT_ROOT/hooks/auto-router-inject.sh"
SETUP_CMD="$PROJECT_ROOT/commands/setup.md"

# Effective router mode the session hook resolves for a given HOME.
resolved_mode() {
    local home_dir="$1" out
    out=$(env -u OCTOPUS_AUTO_ROUTER_MODE -u OCTOPUS_AUTO_INVOKE \
        "HOME=$home_dir" "CLAUDE_PLUGIN_ROOT=$PROJECT_ROOT" \
        "$SESSION_HOOK" 2>/dev/null) || true
    [[ -n "$out" ]] || { echo "off"; return 0; }
    python3 -I - "$out" <<'PY'
import re,sys
raw=sys.argv[1]
m=re.search(r"mode=\\?\"([a-z]+)\\?\"", raw)
print(m.group(1) if m else "off")
PY
}

pref_key() {
    python3 -I - "$1/.claude-octopus/preferences.json" "$2" 2>/dev/null <<'PY'
import json,sys
try:
    with open(sys.argv[1]) as f: d=json.load(f)
except Exception: sys.exit(0)
v=d.get(sys.argv[2])
if v is not None: print(v)
PY
}

write_default() {
    local home_dir="$1"
    ( HOME="$home_dir"; . "$LIB"; octo_pref_write_default "auto_router_mode" '"suggest"' ) \
        >/dev/null 2>&1 || true
}

# --- 1. helper exists -------------------------------------------------------
if grep -q 'octo_pref_write_default()' "$LIB" 2>/dev/null; then
    pass "user-config.sh exposes octo_pref_write_default"
else
    fail "user-config.sh exposes octo_pref_write_default" "helper missing"
fi

# --- 2. writes suggest on a fresh profile -----------------------------------
H1="$TEST_TMP_DIR/home-fresh"; mkdir -p "$H1/.claude-octopus"
write_default "$H1"
check "setup completion writes auto_router_mode=suggest" "suggest" "$(pref_key "$H1" auto_router_mode)"

# --- 3. never clobbers an explicit user preference --------------------------
H2="$TEST_TMP_DIR/home-optout"; mkdir -p "$H2/.claude-octopus"
printf '{"auto_router_mode":"off"}\n' > "$H2/.claude-octopus/preferences.json"
write_default "$H2"
check "an explicit opt-out is never overwritten" "off" "$(pref_key "$H2" auto_router_mode)"

# --- 4. preserves unrelated keys --------------------------------------------
H3="$TEST_TMP_DIR/home-merge"; mkdir -p "$H3/.claude-octopus"
printf '{"OCTO_PROACTIVE_SUGGESTIONS":"off"}\n' > "$H3/.claude-octopus/preferences.json"
write_default "$H3"
check "unrelated preference keys survive the write" "off" "$(pref_key "$H3" OCTO_PROACTIVE_SUGGESTIONS)"
check "new key is added alongside existing ones" "suggest" "$(pref_key "$H3" auto_router_mode)"

# --- 5. file is owner-only --------------------------------------------------
# GNU stat -f means "filesystem status" and prints a report to stdout, so trying
# the BSD format flag first pollutes the captured value on Linux. Probe GNU -c
# first, and accept a result only when it looks like a mode.
file_mode() {
    local f="$1" m
    m=$(stat -c '%a' "$f" 2>/dev/null) || m=""
    if [[ ! "$m" =~ ^[0-7]{3,4}$ ]]; then
        m=$(stat -f '%Lp' "$f" 2>/dev/null) || m=""
    fi
    [[ "$m" =~ ^[0-7]{3,4}$ ]] || m="?"
    printf '%s' "$m"
}
check "preferences.json is written owner-only" "600" "$(file_mode "$H1/.claude-octopus/preferences.json")"

# --- 6. a profile that never ran setup stays dormant ------------------------
H4="$TEST_TMP_DIR/home-never-setup"; mkdir -p "$H4/.claude-octopus"
check "no setup, no preferences file: router stays off" "off" "$(resolved_mode "$H4")"

# --- 7. the written preference actually reaches the hook --------------------
check "hook resolves suggest from the written preference" "suggest" "$(resolved_mode "$H1")"

# --- 8. an explicit opt-out still reaches the hook as off -------------------
check "hook honors the preserved opt-out" "off" "$(resolved_mode "$H2")"

# --- 9. a corrupt preferences file is left untouched ------------------------
H5="$TEST_TMP_DIR/home-corrupt"; mkdir -p "$H5/.claude-octopus"
CORRUPT='{"auto_router_mode": "off"'   # truncated: not valid JSON
printf '%s' "$CORRUPT" > "$H5/.claude-octopus/preferences.json"
write_default "$H5"
check "a corrupt preferences file is not replaced" \
    "$CORRUPT" "$(cat "$H5/.claude-octopus/preferences.json")"
check "a corrupt preferences file leaves routing dormant" "off" "$(resolved_mode "$H5")"

# --- 10. a held lock skips the write rather than clobbering -----------------
H6="$TEST_TMP_DIR/home-locked"; mkdir -p "$H6/.claude-octopus"
mkdir -p "$H6/.claude-octopus/preferences.json.lock"   # simulate a live holder
write_default "$H6"
check "a contended write is skipped, not forced" "" "$(pref_key "$H6" auto_router_mode)"
rmdir "$H6/.claude-octopus/preferences.json.lock" 2>/dev/null || true
write_default "$H6"
check "the write succeeds once the lock clears" "suggest" "$(pref_key "$H6" auto_router_mode)"

# --- 11. the lock is released after a normal write --------------------------
if [[ -d "$H1/.claude-octopus/preferences.json.lock" ]]; then
    fail "lock is released after a successful write" "lock directory left behind"
else
    pass "lock is released after a successful write"
fi

# --- 12. the helper leaves no trap behind for the caller --------------------
# A sourced library must not arm a RETURN trap: under `set -T` plus `set -u` it
# stays live for later returns and then expands an out-of-scope path, killing
# the caller. Reproduced as exit 127 "prefs_file: unbound variable" before the
# locked body was split into its own function.
H7="$TEST_TMP_DIR/home-trap"; mkdir -p "$H7/.claude-octopus"
trap_out=$(HOME="$H7" bash -c '
    set -T -u
    . "$1"
    octo_pref_write_default "auto_router_mode" "\"suggest\"" >/dev/null 2>&1
    later() { :; }
    later
    echo CALLER_SURVIVED
' _ "$LIB" 2>&1 | tail -1) || true
check "no RETURN trap leaks into the caller under set -T -u" "CALLER_SURVIVED" "$trap_out"

# --- 13. an unreadable existing file is never replaced ----------------------
# Falling back to "{}" on a failed read would let the write discard every key
# the user has. Skipping the write is the only safe response.
H8="$TEST_TMP_DIR/home-unreadable"; mkdir -p "$H8/.claude-octopus"
UNREADABLE="$H8/.claude-octopus/preferences.json"
printf '{"OCTO_PROACTIVE_SUGGESTIONS":"off","keep_me":"yes"}\n' > "$UNREADABLE"
chmod 000 "$UNREADABLE" 2>/dev/null || true
if [[ -r "$UNREADABLE" ]]; then
    # Running as root, or a filesystem that ignores the mode bits.
    test_case "an unreadable preferences file is not replaced"
    test_skip "cannot make the file unreadable in this environment"
else
    write_default "$H8"
    chmod 600 "$UNREADABLE" 2>/dev/null || true
    check "an unreadable preferences file is not replaced" \
        "yes" "$(pref_key "$H8" keep_me)"
    check "an unreadable file leaves the new key unset" \
        "" "$(pref_key "$H8" auto_router_mode)"
fi

# --- 14. a failed write releases the lock under set -e ----------------------
# A bare call plus `rc=$?` would let errexit kill the caller before the unlock,
# stranding the lock directory and taking setup down with it.
H9="$TEST_TMP_DIR/home-failwrite"; mkdir -p "$H9/.claude-octopus"
FAKEBIN="$TEST_TMP_DIR/failbin"; mkdir -p "$FAKEBIN"
printf '#!/bin/sh\nexit 1\n' > "$FAKEBIN/mv"
chmod 755 "$FAKEBIN/mv"
# The call is bare, exactly as commands/setup.md invokes it. Adding `|| true`
# here would create the condition context that suppresses errexit and make this
# assertion vacuous.
fail_out=$(PATH="$FAKEBIN:$PATH" HOME="$H9" bash -c '
    set -e
    . "$1"
    octo_pref_write_default "auto_router_mode" "\"suggest\"" >/dev/null 2>&1
    echo CALLER_SURVIVED
' _ "$LIB" 2>&1 | tail -1) || true
check "a failed write does not kill the caller under set -e" "CALLER_SURVIVED" "$fail_out"
if [[ -d "$H9/.claude-octopus/preferences.json.lock" ]]; then
    fail "a failed write still releases the lock" "lock directory stranded"
else
    pass "a failed write still releases the lock"
fi

# --- 15. invoke is never written automatically ------------------------------
if grep -nE 'octo_pref_write_default[[:space:]]+"auto_router_mode"[[:space:]]+.?"invoke"' "$SETUP_CMD" >/dev/null 2>&1; then
    fail "setup never auto-enables invoke" "setup writes invoke"
else
    pass "setup never auto-enables invoke"
fi

# --- 16. setup persists the preference at its completion point --------------
if grep -q 'octo_pref_write_default "auto_router_mode"' "$SETUP_CMD" 2>/dev/null; then
    pass "setup.md persists auto_router_mode on completion"
else
    fail "setup.md persists auto_router_mode on completion" "setup.md does not call the helper"
fi

# --- 17. setup states the consent boundary to the user ----------------------
if grep -qi 'suggest' "$SETUP_CMD" 2>/dev/null; then
    pass "setup.md tells the user suggestions were enabled"
else
    fail "setup.md tells the user suggestions were enabled" "no user-facing mention of suggest mode"
fi

test_summary
;;

orchestrate-cwd-routing)
set -euo pipefail

# Session-level octo overrides (e.g. exported via ~/.claude/settings.json env)
# change dispatch routing and must not leak into these assertions.
unset OCTOPUS_AGY_MODEL OCTOPUS_AGENT_TIMEOUT

# Behavioral coverage for the orchestrate.sh dispatch fixes (bug report 260609):
#   1. Bare provider names in routing.roles/.phases must never be returned as a
#      MODEL name for another provider (codex was dispatched --model perplexity).
#   2. Spawned claude --print subprocesses must pre-approve read tools so Read
#      is not denied in headless permission mode.
#   3. PROJECT_ROOT falls back to CLAUDE_PROJECT_DIR (or warns) when callers
#      invoke orchestrate.sh from inside the plugin install.
#   4. Command docs no longer instruct `cd` into the plugin before dispatch.

SCRIPT_DIR="$SUITE_DIR"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Orchestrate cwd + model routing (bug 260609)"

# dispatch.sh / model-resolver.sh call log() outside orchestrate.sh; stub it.
log() { :; }
export _BARE_OPT=""
export OCTOPUS_PLATFORM="${OCTOPUS_PLATFORM:-Linux}"
export PLUGIN_DIR="${PLUGIN_DIR:-$PROJECT_ROOT}"

# shellcheck disable=SC1091
source "$PROJECT_ROOT/scripts/lib/model-resolver.sh" 2>/dev/null || true
# shellcheck disable=SC1091
source "$PROJECT_ROOT/scripts/lib/dispatch.sh" 2>/dev/null || true

if ! declare -f resolve_octopus_model >/dev/null 2>&1; then
    test_case "resolve_octopus_model() is defined"
    test_fail "resolve_octopus_model not sourced from model-resolver.sh"
    test_summary
    exit 1
fi
if ! declare -f get_agent_command >/dev/null 2>&1; then
    test_case "get_agent_command() is defined"
    test_fail "get_agent_command not sourced from dispatch.sh"
    test_summary
    exit 1
fi

# ═══════════════════════════════════════════════════════════════════════════════
# Fixture: temp HOME with a providers.json whose role routing uses a bare
# provider name — the exact config shape that produced `--model perplexity`.
# ═══════════════════════════════════════════════════════════════════════════════

# Use the framework's shared temp dir (created by test_suite, cleaned by its
# EXIT trap) instead of a private mktemp + trap.
FIXTURE_HOME="$TEST_TMP_DIR/fixture-home"
mkdir -p "$FIXTURE_HOME/.claude-octopus/config"
cat > "$FIXTURE_HOME/.claude-octopus/config/providers.json" << 'EOF'
{
  "version": "3.0",
  "providers": {},
  "routing": {
    "phases": {},
    "roles": {
      "researcher": "perplexity"
    }
  }
}
EOF

# resolve_octopus_model reads ${HOME}/.claude-octopus/config/providers.json and
# memoizes per cache_key; use a unique CLAUDE_CODE_SESSION per call so the
# /tmp persistent cache never bleeds between assertions.
resolve_with_fixture() {
    local provider="$1" agent_type="$2" phase="$3" role="$4"
    HOME="$FIXTURE_HOME" CLAUDE_CODE_SESSION="cwdtest-$$-$RANDOM" \
        bash -c '
            log() { :; }
            export PLUGIN_DIR="$1"
            source "$1/scripts/lib/model-resolver.sh" 2>/dev/null
            shift
            resolve_octopus_model "$@"
        ' _ "$PROJECT_ROOT" "$provider" "$agent_type" "$phase" "$role"
}

test_role_route_not_leaked_to_codex() {
    test_case "routing.roles researcher=perplexity is not returned as a codex model"
    local got
    got="$(resolve_with_fixture codex codex probe researcher)"
    if [[ "$got" != "perplexity" ]]; then
        test_pass
    else
        test_fail "codex resolved model 'perplexity' — would dispatch 'codex exec --model perplexity'"
    fi
}

test_role_route_not_leaked_to_legacy_google_alias() {
    test_case "routing.roles researcher=perplexity is not returned as an Antigravity model"
    local got
    got="$(resolve_with_fixture gemini gemini probe researcher)"
    if [[ "$got" != "perplexity" ]]; then
        test_pass
    else
        test_fail "legacy Google alias resolved model 'perplexity' — would 404 and burn a fallback retry"
    fi
}

test_role_route_not_a_model_for_perplexity_itself() {
    test_case "perplexity provider falls through to a real model, not the literal 'perplexity'"
    local got
    got="$(resolve_with_fixture perplexity perplexity probe researcher)"
    if [[ -n "$got" && "$got" != "perplexity" ]]; then
        test_pass
    else
        test_fail "expected a concrete model (e.g. sonar), got: '$got'"
    fi
}

test_colon_route_still_resolves() {
    test_case "provider:type routing (codex:mini) still resolves for the matching provider"
    mkdir -p "$FIXTURE_HOME/.claude-octopus/config"
    cat > "$FIXTURE_HOME/.claude-octopus/config/providers.json" << 'EOF'
{
  "version": "3.0",
  "providers": {"codex": {"mini": "gpt-5.4-mini"}},
  "routing": {"phases": {}, "roles": {"researcher": "codex:codex-mini"}}
}
EOF
    local got
    got="$(resolve_with_fixture codex codex probe researcher)"
    if [[ "$got" == "gpt-5.4-mini" ]]; then
        test_pass
    else
        test_fail "colon-form route should resolve to gpt-5.4-mini, got: '$got'"
    fi
}

test_invalid_nested_route_fails_closed() {
    test_case "invalid provider:type routing fails closed instead of falling back"
    mkdir -p "$FIXTURE_HOME/.claude-octopus/config"
    cat > "$FIXTURE_HOME/.claude-octopus/config/providers.json" << 'EOF'
{
  "version": "3.0",
  "providers": {"codex": {"unsafe": "bad;touch"}},
  "routing": {"phases": {}, "roles": {"researcher": "codex:codex-unsafe"}}
}
EOF
    local got=""
    if got="$(resolve_with_fixture codex codex probe researcher 2>/dev/null)"; then
        test_fail "expected invalid nested route to fail, got fallback/model: '$got'"
    else
        test_pass
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Claude subprocess permission flags (Read blocked in headless --print mode)
# ═══════════════════════════════════════════════════════════════════════════════

test_claude_grants_read_tools() {
    test_case "get_agent_command claude → pre-approves Read,Glob,Grep"
    local got; got="$(get_agent_command claude probe researcher)"
    [[ "$got" == *"--allowed-tools Read,Glob,Grep"* ]] && test_pass || test_fail "missing --allowed-tools, got: $got"
}

test_claude_sonnet_grants_read_tools() {
    test_case "get_agent_command claude-sonnet → pre-approves Read,Glob,Grep"
    local got; got="$(get_agent_command claude-sonnet probe researcher)"
    [[ "$got" == *"--allowed-tools Read,Glob,Grep"* ]] && test_pass || test_fail "missing --allowed-tools, got: $got"
}

test_claude_implementer_accepts_edits() {
    test_case "get_agent_command claude (implementer) → acceptEdits + write tools"
    local got; got="$(get_agent_command claude tangle implementer)"
    if [[ "$got" == *"--permission-mode acceptEdits"* && "$got" == *"Edit,Write"* ]]; then
        test_pass
    else
        test_fail "implementer role missing write grants, got: $got"
    fi
}


test_claude_developer_accepts_edits() {
    test_case "get_agent_command claude (developer) → acceptEdits + write tools"
    local got; got="$(get_agent_command claude develop developer)"
    if [[ "$got" == *"--permission-mode acceptEdits"* && "$got" == *"--allowed-tools Read,Glob,Grep,Edit,Write"* ]]; then
        test_pass
    else
        test_fail "developer role missing write grants, got: $got"
    fi
}

test_claude_researcher_no_write_grant() {
    test_case "get_agent_command claude (researcher) → no acceptEdits/write grant"
    local got; got="$(get_agent_command claude probe researcher)"
    if [[ "$got" != *"acceptEdits"* && "$got" != *"Edit,Write"* ]]; then
        test_pass
    else
        test_fail "researcher role unexpectedly write-capable: $got"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Retired provider compatibility
# ═══════════════════════════════════════════════════════════════════════════════

test_legacy_google_alias_uses_agy_adapter() {
    test_case "legacy Gemini provider ID resolves to the Antigravity adapter"
    local got
    got="$(
        get_agent_model() { echo "default"; }
        get_agent_command gemini probe researcher
    )"
    [[ "$got" == *"agy-exec.sh"* && "$got" != *"gemini-exec.sh"* ]] && test_pass || test_fail "legacy alias did not use AGY adapter: $got"
}

test_dispatch_without_optional_migration_helper_stays_silent() {
    test_case "dispatch stays silent when provider-routing migration helper is not sourced"
    local err_out err
    err_out=$(mktemp)
    unset -f migrate_provider_config 2>/dev/null || true
    get_agent_model codex probe researcher >/dev/null 2>"$err_out" || true
    err=$(<"$err_out")
    rm -f "$err_out"
    if [[ "$err" != *"migrate_provider_config: command not found"* ]]; then
        test_pass
    else
        test_fail "dispatch called an optional helper that was not sourced: $err"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# PROJECT_ROOT resolution when invoked from inside the plugin install
# ═══════════════════════════════════════════════════════════════════════════════

test_warns_when_cwd_is_plugin() {
    test_case "orchestrate.sh warns when invoked from the plugin dir without CLAUDE_PROJECT_DIR"
    local stderr_out
    stderr_out="$(cd "$PROJECT_ROOT" && env -u CLAUDE_PROJECT_DIR -u OCTOPUS_PROJECT_DIR \
        bash scripts/orchestrate.sh version 2>&1 >/dev/null || true)"
    if [[ "$stderr_out" == *"invoked from inside the plugin install"* ]]; then
        test_pass
    else
        test_fail "expected plugin-cwd warning on stderr"
    fi
}

test_no_warn_with_claude_project_dir() {
    test_case "orchestrate.sh silently redirects PROJECT_ROOT when CLAUDE_PROJECT_DIR is set"
    local stderr_out
    stderr_out="$(cd "$PROJECT_ROOT" && env -u OCTOPUS_PROJECT_DIR CLAUDE_PROJECT_DIR="$FIXTURE_HOME" \
        bash scripts/orchestrate.sh version 2>&1 >/dev/null || true)"
    if [[ "$stderr_out" != *"invoked from inside the plugin install"* ]]; then
        test_pass
    else
        test_fail "warning fired despite CLAUDE_PROJECT_DIR fallback"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# Docs regression: no `cd` into the plugin before orchestrate.sh
# ═══════════════════════════════════════════════════════════════════════════════

test_docs_do_not_cd_into_plugin() {
    test_case "no tracked doc instructs 'cd .claude-octopus/plugin && bash scripts/'"
    local hits
    hits="$(cd "$PROJECT_ROOT" && git grep -l 'cd "\${HOME}/.claude-octopus/plugin" && bash scripts/' -- '*.md' 2>/dev/null || true)"
    if [[ -z "$hits" ]]; then
        test_pass
    else
        test_fail "cd-into-plugin pattern reintroduced in: $hits"
    fi
}

# ═══════════════════════════════════════════════════════════════════════════════
# RUN
# ═══════════════════════════════════════════════════════════════════════════════

test_role_route_not_leaked_to_codex
test_role_route_not_leaked_to_legacy_google_alias
test_role_route_not_a_model_for_perplexity_itself
test_colon_route_still_resolves
test_invalid_nested_route_fails_closed

test_claude_grants_read_tools
test_claude_sonnet_grants_read_tools
test_claude_implementer_accepts_edits
test_claude_developer_accepts_edits
test_claude_researcher_no_write_grant

test_legacy_google_alias_uses_agy_adapter
test_dispatch_without_optional_migration_helper_stays_silent

test_warns_when_cwd_is_plugin
test_no_warn_with_claude_project_dir

test_docs_do_not_cd_into_plugin

test_summary
;;
*) printf 'Unknown C3b group: %s\n' "$group_name" >&2; exit 2 ;;
esac
