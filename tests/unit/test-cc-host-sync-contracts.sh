#!/usr/bin/env bash
# Claude Code host-sync contracts consolidated from historical version suites
# (v2.1.12, v8.1.0, v8.2.0, v8.40, v8.48, CC v2.1.78-83, v2.1.84-91,
# v2.1.126-131, v2.1.132). Capability flags are verified by running
# detect_claude_code_version against a fake `claude` at each release boundary,
# so a flag must turn on at its release and stay off one patch earlier.
# Hermetic: no real Claude Code, provider CLI, or network access is needed.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Claude Code host-sync contracts"

export HOME="$TEST_TMP_DIR/home" TMPDIR="$TEST_TMP_DIR" PYTHONDONTWRITEBYTECODE=1
mkdir -p "$HOME"
release_smoke_pids="$TEST_TMP_DIR/release-smoke-http.pids"
reap_release_smoke_servers() {
    local spid=""
    if [[ -s "${release_smoke_pids:-}" ]]; then
        while IFS= read -r spid; do
            [[ "$spid" =~ ^[0-9]+$ ]] || continue
            kill -TERM "$spid" 2>/dev/null || true
            kill -KILL "$spid" 2>/dev/null || true
        done < "$release_smoke_pids"
        : > "$release_smoke_pids" 2>/dev/null || true
    fi
}
cleanup_host_sync_suite() {
    trap '' INT TERM HUP
    reap_release_smoke_servers
    cleanup_test_environment
}
trap cleanup_host_sync_suite EXIT
trap 'cleanup_host_sync_suite; trap - EXIT INT; kill -INT $$' INT
trap 'cleanup_host_sync_suite; trap - EXIT TERM; kill -TERM $$' TERM
trap 'cleanup_host_sync_suite; trap - EXIT HUP; kill -HUP $$' HUP

ORCH="$PROJECT_ROOT/scripts/orchestrate.sh"
PROVIDERS="$PROJECT_ROOT/scripts/lib/providers.sh"
DOCTOR="$PROJECT_ROOT/scripts/lib/doctor.sh"
HOOKS_JSON="$PROJECT_ROOT/hooks/claude-hooks.json"
HOOKS_DIR="$PROJECT_ROOT/hooks"
SRC="$TEST_TMP_DIR/all-src.sh"
cat "$ORCH" "$PROJECT_ROOT/scripts/lib/"*.sh > "$SRC"
src_has() { grep -q -- "$1" "${2:-$SRC}"; }
check() {
    local name="$1"
    shift
    test_case "$name"
    if "$@" >/dev/null 2>&1; then test_pass; else test_fail "$name"; fi
}

# ════════════════════════════════════════════════════════════════════════════
# Capability detection at release boundaries.
# ════════════════════════════════════════════════════════════════════════════
fake_bin="$TEST_TMP_DIR/fake-claude"
mkdir -p "$fake_bin"
printf '#!/bin/sh\n[ "$1" = --version ] && echo "$OCTOPUS_TEST_VERSION (Claude Code)"\nexit 0\n' > "$fake_bin/claude"
chmod +x "$fake_bin/claude"
DETECT_LOG="$TEST_TMP_DIR/detect.log"
FLAG_DECLS="$(grep -E '^SUPPORTS_[A-Z0-9_]+=false' "$ORCH" | sed 's/[[:space:]]*#.*//')"
log() { :; }
# shellcheck source=../../scripts/lib/providers.sh
source "$PROVIDERS"
# flags_at VERSION: enabled SUPPORTS_* names after detection (cached per version).
flags_at() {
    local cache="$TEST_TMP_DIR/flags-$1"
    if [[ ! -f "$cache" ]]; then
        (
            set +u
            detect_version="$1"
            log() { printf '%s\n' "$*" >> "$DETECT_LOG.$detect_version"; }
            eval "$FLAG_DECLS"
            export PATH="$fake_bin:$PATH" OCTOPUS_HOST=claude OCTOPUS_TEST_VERSION="$1" \
                OCTOPUS_SKIP_PROVIDER_PROBES=true OCTOPUS_DISABLE_BARE=1
            detect_claude_code_version >/dev/null 2>&1 || true
            set | grep -E '^SUPPORTS_[A-Z0-9_]+=true$' | cut -d= -f1 | sort
        ) > "$cache"
    fi
    cat "$cache"
}
# enabled_between OFF ON FLAG...: each flag is off at OFF and on at ON.
enabled_between() {
    local off="$1" on="$2" flag missing=""
    shift 2
    test_case "capabilities enabled by Claude Code v$on (off at v$off): $*"
    for flag in "$@"; do
        grep -qx "SUPPORTS_$flag" <<< "$(flags_at "$off")" && missing="$missing ${flag}@v$off"
        grep -qx "SUPPORTS_$flag" <<< "$(flags_at "$on")" || missing="$missing !${flag}@v$on"
    done
    if [[ -z "$missing" ]]; then test_pass; else test_fail "unexpected flag state:$missing"; fi
}
enabled_between 2.1.11 2.1.12 TASK_MANAGEMENT BASH_WILDCARDS
enabled_between 2.1.15 2.1.16 FORK_CONTEXT AGENT_FIELD
enabled_between 2.1.32 2.1.33 PERSISTENT_MEMORY HOOK_EVENTS AGENT_TYPE_ROUTING
enabled_between 2.1.33 2.1.34 CONTINUATION
enabled_between 2.1.50 2.1.51 REMOTE_CONTROL NPM_PLUGIN_REGISTRIES FAST_BASH AGGRESSIVE_DISK_PERSIST \
    ACCOUNT_ENV_VARS MANAGED_SETTINGS_PLATFORM
enabled_between 2.1.58 2.1.59 NATIVE_AUTO_MEMORY AGENT_MEMORY_GC SMART_BASH_PREFIXES
enabled_between 2.1.71 2.1.72 AGENT_MODEL_OVERRIDE EFFORT_REDESIGN DISABLE_CRON_ENV PARALLEL_TOOL_RESILIENCE
enabled_between 2.1.75 2.1.76 POST_COMPACT_HOOK ELICITATION_HOOKS
enabled_between 2.1.77 2.1.78 STOP_FAILURE_HOOK PLUGIN_DATA_DIR AGENT_EFFORT
enabled_between 2.1.79 2.1.80 SKILL_EFFORT RATE_LIMIT_STATUSLINE
enabled_between 2.1.82 2.1.83 CWD_CHANGED_HOOK FILE_CHANGED_HOOK MANAGED_SETTINGS_D ENV_SCRUB \
    AGENT_INITIAL_PROMPT TASKOUTPUT_DEPRECATED
enabled_between 2.1.83 2.1.84 TASK_CREATED_HOOK SKILL_PATHS USER_CONFIG
enabled_between 2.1.84 2.1.85 HOOK_CONDITIONAL_IF HOOK_ASK_ANSWER
enabled_between 2.1.85 2.1.86 SKILL_DESC_250
enabled_between 2.1.86 2.1.87 BARE_FLAG MODEL_CAP_ENV_VARS CONSOLE_AUTH WORKTREE_HTTP_HOOKS
enabled_between 2.1.87 2.1.88 DEEP_LINK_5K
enabled_between 2.1.88 2.1.89 SESSION_ID_HEADER PERMISSION_DENIED_HOOK DEFER_PERMISSION NO_FLICKER
enabled_between 2.1.89 2.1.90 MARKETPLACE_OFFLINE
enabled_between 2.1.90 2.1.91 PLUGIN_EXECUTABLES MCP_RESULT_SIZE DISABLE_SKILL_SHELL MULTILINE_DEEP_LINKS
enabled_between 2.1.125 2.1.126 GATEWAY_MODEL_DISCOVERY PROJECT_PURGE SKILL_ACTIVATED_OTEL_TRIGGER
enabled_between 2.1.127 2.1.128 PLUGIN_ZIP_DIR MCP_TOOL_COUNTS MCP_WORKSPACE_RESERVED LOCAL_SETTINGS_SUGGESTIONS \
    SUBPROCESS_OTEL_SCRUB INIT_PLUGIN_ERRORS PARALLEL_SHELL_READONLY_RESILIENCE PLUGIN_UPDATE_NPM
enabled_between 2.1.128 2.1.129 PLUGIN_URL FORCE_SYNC_OUTPUT PACKAGE_MANAGER_AUTO_UPDATE EXPERIMENTAL_MANIFEST_KEYS \
    GATEWAY_MODEL_DISCOVERY_OPT_IN SKILL_OVERRIDES PR_COUNT_MCP_OTEL
enabled_between 2.1.131 2.1.132 BASH_SESSION_ID_ENV

test_case "every boundary-tested capability is declared false in orchestrate.sh"
undeclared=""
for flag in TASK_MANAGEMENT FORK_CONTEXT BASH_WILDCARDS AGENT_FIELD PERSISTENT_MEMORY HOOK_EVENTS \
    AGENT_TYPE_ROUTING CONTINUATION REMOTE_CONTROL NPM_PLUGIN_REGISTRIES FAST_BASH AGGRESSIVE_DISK_PERSIST \
    ACCOUNT_ENV_VARS MANAGED_SETTINGS_PLATFORM NATIVE_AUTO_MEMORY AGENT_MEMORY_GC SMART_BASH_PREFIXES \
    AGENT_MODEL_OVERRIDE EFFORT_REDESIGN DISABLE_CRON_ENV STOP_FAILURE_HOOK PLUGIN_DATA_DIR AGENT_EFFORT \
    CWD_CHANGED_HOOK FILE_CHANGED_HOOK MANAGED_SETTINGS_D ENV_SCRUB AGENT_INITIAL_PROMPT SKILL_EFFORT \
    RATE_LIMIT_STATUSLINE TASK_CREATED_HOOK SKILL_PATHS USER_CONFIG HOOK_CONDITIONAL_IF HOOK_ASK_ANSWER \
    SKILL_DESC_250 TASKOUTPUT_DEPRECATED POST_COMPACT_HOOK ELICITATION_HOOKS BARE_FLAG MODEL_CAP_ENV_VARS \
    CONSOLE_AUTH WORKTREE_HTTP_HOOKS SESSION_ID_HEADER PERMISSION_DENIED_HOOK DEFER_PERMISSION NO_FLICKER \
    DEEP_LINK_5K MARKETPLACE_OFFLINE PLUGIN_EXECUTABLES \
    MCP_RESULT_SIZE DISABLE_SKILL_SHELL MULTILINE_DEEP_LINKS GATEWAY_MODEL_DISCOVERY PROJECT_PURGE \
    SKILL_ACTIVATED_OTEL_TRIGGER PLUGIN_ZIP_DIR MCP_TOOL_COUNTS MCP_WORKSPACE_RESERVED LOCAL_SETTINGS_SUGGESTIONS \
    SUBPROCESS_OTEL_SCRUB INIT_PLUGIN_ERRORS PARALLEL_SHELL_READONLY_RESILIENCE PLUGIN_UPDATE_NPM PLUGIN_URL \
    FORCE_SYNC_OUTPUT PACKAGE_MANAGER_AUTO_UPDATE EXPERIMENTAL_MANIFEST_KEYS GATEWAY_MODEL_DISCOVERY_OPT_IN \
    SKILL_OVERRIDES PR_COUNT_MCP_OTEL BASH_SESSION_ID_ENV; do
    grep -q "^SUPPORTS_${flag}=false" "$ORCH" || undeclared="$undeclared $flag"
done
if [[ -z "$undeclared" ]]; then test_pass; else test_fail "undeclared:$undeclared"; fi
check "the runtime still tracks at least 80 SUPPORTS_* capabilities" \
    bash -c '[[ "$(grep -c "^SUPPORTS_.*=false" "$1")" -ge 80 ]]' _ "$SRC"
test_case "version detection blocks stay in ascending order"
prev="" out_of_order=0
while IFS= read -r line; do
    ver=$(grep -o '"2\.[0-9]\.[0-9]*"' <<< "$line" | tr -d '"') || ver=""
    if [[ -n "$prev" && -n "$ver" && "$(printf '%s\n%s' "$prev" "$ver" | sort -V | head -1)" != "$prev" ]]; then
        out_of_order=$((out_of_order + 1))
    fi
    [[ -z "$ver" ]] || prev="$ver"
done < <(grep 'version_compare.*CLAUDE_CODE_VERSION' "$PROVIDERS")
if [[ "$out_of_order" -eq 0 ]]; then test_pass; else test_fail "$out_of_order inversions"; fi

flags_at 2.1.284 >/dev/null
test_case "detection logs report the synced capabilities"
missing_labels=""
for label in "Continuation: true" "Persistent Memory" "Hook Events" "Agent Type Routing" "Remote Control:" \
    "NPM Registries:" "Fast Bash:" "Disk Persist:" "Agent Model Override" "Effort Redesign" "Disable Cron Env" \
    "StopFailure Hook" "CwdChanged Hook" "Gateway Models" "Project Purge" "Plugin Zip Dir" "Plugin URL" \
    "Skill Overrides" "Init Plugin Errors" "Bash Session ID Env"; do
    grep -qF "$label" "$DETECT_LOG.2.1.284" || missing_labels="$missing_labels [$label]"
done
if [[ -z "$missing_labels" ]]; then test_pass; else test_fail "missing log labels:$missing_labels"; fi
check "pruned v2.1.70-71 banner flags and detection blocks stay removed" \
    bash -c 'for flag in SUPPORTS_VSCODE_PLAN_VIEW SUPPORTS_IMAGE_CACHE_COMPACTION \
                 SUPPORTS_RENAME_WHILE_PROCESSING SUPPORTS_NATIVE_LOOP \
                 SUPPORTS_RUNTIME_DEBUG SUPPORTS_FAST_BRIDGE_RECONNECT; do
                 ! grep -q "^${flag}=false" "$1" || exit 1
             done
             ! grep -q "version_compare.*\"2\\.1\\.70\"" "$1" &&
             ! grep -q "version_compare.*\"2\\.1\\.71\"" "$1" &&
             ! grep -q "VSCode Plan:.*SUPPORTS_VSCODE_PLAN_VIEW" "$1" &&
             ! grep -q "Native Loop:.*SUPPORTS_NATIVE_LOOP" "$1"' _ "$SRC"
check "version detection tolerates a missing Claude CLI" src_has 'detect_claude_code_version.*2>/dev/null.*|| true'
check "--bare is probed, exported, and defaulted for subprocess dispatch" \
    bash -c 'grep -q "export _BARE_OPT" "$1" && grep -q _BARE_OPT "$2" && grep -q "_BARE_OPT=\"\${_BARE_OPT:-}\"" "$3"' \
    _ "$PROVIDERS" "$PROJECT_ROOT/scripts/lib/dispatch.sh" "$PROJECT_ROOT/scripts/lib/agent-utils.sh"
check "README Claude Code badge matches the runtime minimum" \
    bash -c 'min=$(sed -n "s/.*local min_version=\"\([^\"]*\)\".*/\1/p" "$1" | head -1); [[ -n "$min" ]] && grep -Fq "v${min}+" "$2"' \
    _ "$ORCH" "$PROJECT_ROOT/README.md"

# ════════════════════════════════════════════════════════════════════════════
# Doctor guidance and release smoke gates.
# ════════════════════════════════════════════════════════════════════════════
test_case "doctor reports every synced capability tip"
missing_tips=""
for tip in gateway-model-discovery project-purge skill-activated-otel plugin-zip-dir plugin-url force-sync-output \
    package-manager-auto-update experimental-manifest-keys skill-overrides mcp-workspace-reserved init-plugin-errors \
    pr-count-mcp-otel bash-session-id-env post-compact-hook bare-flag model-cap-env-vars console-auth \
    plugin-executables mcp-result-size marketplace-offline disable-skill-shell rate-limit-hud-fallback \
    managed-settings-fragment elicitation-hooks session-id-header deep-link-5k worktree-http-hooks multiline-deep-links; do
    grep -q "\"$tip\"" "$DOCTOR" || missing_tips="$missing_tips $tip"
done
if [[ -z "$missing_tips" ]]; then test_pass; else test_fail "missing doctor tips:$missing_tips"; fi
check "doctor covers StopFailure, CwdChanged, plugin data, gateway opt-in, skillOverrides, and MCP workspace" \
    bash -c 'for p in SUPPORTS_STOP_FAILURE_HOOK SUPPORTS_CWD_CHANGED_HOOK CLAUDE_PLUGIN_DATA \
             CLAUDE_CODE_ENABLE_GATEWAY_MODEL_DISCOVERY skillOverrides "mcpServers.*workspace"; do grep -q "$p" "$1" || exit 1; done' _ "$DOCTOR"
VALIDATE_RELEASE="$PROJECT_ROOT/scripts/validate-release.sh"
check "release validation smoke-tests --plugin-dir zips and --plugin-url" \
    bash -c 'grep -Fq "claude --plugin-dir \"\$PLUGIN_ZIP\"" "$1" && grep -q -- "--plugin-url" "$1"' _ "$VALIDATE_RELEASE"
test_case "runtime release smoke stays opt-in when OCTOPUS_RELEASE_RUNTIME_SMOKE is unset and runs when enabled"
release_smoke_bin="$TEST_TMP_DIR/release-smoke-bin"
release_smoke_calls="$TEST_TMP_DIR/release-smoke-claude.calls"
release_smoke_tmp="$TEST_TMP_DIR/release-smoke-tmp"
mkdir -p "$release_smoke_bin" "$release_smoke_tmp"
cat > "$release_smoke_bin/claude" <<'EOF_CLAUDE_SMOKE'
#!/bin/sh
printf '%s\n' "$*" >> "$RELEASE_SMOKE_CALLS"
if [ "${1:-}" = "--help" ]; then
    printf '%s\n' "  --plugin-dir <path>  Load plugin directory or .zip archive" "  --plugin-url <url>   Load plugin archive URL"
fi
exit 0
EOF_CLAUDE_SMOKE
cat > "$release_smoke_bin/zip" <<'EOF_ZIP_SMOKE'
#!/bin/sh
printf 'PK\n' > "$2"
exit 0
EOF_ZIP_SMOKE
real_python3="$(command -v python3)"
cat > "$release_smoke_bin/python3" <<EOF_PY_SMOKE
#!/bin/sh
case " \$* " in
    *" http.server "*)
        if [ -n "\${RELEASE_SMOKE_PIDS:-}" ]; then
            printf '%s\n' "\$\$" >> "\$RELEASE_SMOKE_PIDS"
        fi
        ;;
esac
exec "$real_python3" -B "\$@"
EOF_PY_SMOKE
chmod +x "$release_smoke_bin/claude" "$release_smoke_bin/zip" "$release_smoke_bin/python3"
release_smoke_port="$(python3 -B -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')"
: > "$release_smoke_calls"
: > "$release_smoke_pids"
release_out_off="$(
    unset OCTOPUS_RELEASE_RUNTIME_SMOKE
    PATH="$release_smoke_bin:$PATH" TMPDIR="$release_smoke_tmp" \
    RELEASE_SMOKE_CALLS="$release_smoke_calls" \
    RELEASE_SMOKE_PIDS="$release_smoke_pids" \
        bash "$VALIDATE_RELEASE" 2>&1
)" || true
reap_release_smoke_servers
calls_off="$(cat "$release_smoke_calls")"
: > "$release_smoke_calls"
release_out_on="$(
    PATH="$release_smoke_bin:$PATH" TMPDIR="$release_smoke_tmp" \
    RELEASE_SMOKE_CALLS="$release_smoke_calls" \
    RELEASE_SMOKE_PIDS="$release_smoke_pids" \
    OCTOPUS_RELEASE_RUNTIME_SMOKE=1 \
    OCTOPUS_RELEASE_SMOKE_PORT="$release_smoke_port" \
        bash "$VALIDATE_RELEASE" 2>&1
)" || true
reap_release_smoke_servers
calls_on="$(cat "$release_smoke_calls")"
if grep -Fq "Runtime plugin load smoke is opt-in" <<< "$release_out_off" &&
   ! grep -Fq -- "--plugin-dir" <<< "$calls_off" &&
   ! grep -Fq -- "--plugin-url" <<< "$calls_off" &&
   grep -Fq "Runtime --plugin-dir zip smoke passed" <<< "$release_out_on" &&
   grep -Fq "Runtime --plugin-url smoke passed" <<< "$release_out_on" &&
   grep -Fq -- "--plugin-dir" <<< "$calls_on" &&
   grep -Fq -- "--plugin-url" <<< "$calls_on"; then
    test_pass
else
    test_fail "release smoke gate did not honor OCTOPUS_RELEASE_RUNTIME_SMOKE unset vs 1"
fi

# ════════════════════════════════════════════════════════════════════════════
# Session identity (v2.1.132) and persistent plugin data (v2.1.78).
# ════════════════════════════════════════════════════════════════════════════
SESSION_LIB="$PROJECT_ROOT/scripts/lib/session-id.sh"
session_id() {
    bash -c '
        source "$1"
        unset OCTOPUS_HOST CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CODE_SESSION CODEX_SESSION_ID CODEX_TASK_ID
        case "$2" in
            claude-preferred) OCTOPUS_HOST=claude; CLAUDE_CODE_SESSION_ID=cc132; CLAUDE_SESSION_ID=legacy ;;
            hook-json) OCTOPUS_HOST=claude ;;
            codex-host) OCTOPUS_HOST=codex; CLAUDE_CODE_SESSION_ID=cc132; CODEX_SESSION_ID=codex-77 ;;
            codex-session) CODEX_SESSION_ID=expected ;;
            codex-task) CODEX_TASK_ID=expected ;;
            empty-codex-session) OCTOPUS_HOST=""; CODEX_SESSION_ID=""; CODEX_TASK_ID=expected ;;
            claude-precedence) CLAUDE_CODE_SESSION_ID=expected; CODEX_SESSION_ID=other ;;
            explicit-claude) OCTOPUS_HOST=claude; CODEX_SESSION_ID=other ;;
        esac
        octo_resolve_session_id fallback "$3"
    ' _ "$SESSION_LIB" "$1" '{"session_id":"hook-session"}'
}
for scenario in claude-preferred:cc132 hook-json:hook-session codex-host:codex-77 codex-session:expected \
                codex-task:expected empty-codex-session:expected claude-precedence:expected explicit-claude:hook-session; do
    check "session identity: ${scenario%%:*} resolves ${scenario#*:}" test "$(session_id "${scenario%%:*}")" = "${scenario#*:}"
done
check "orchestrate prefers CLAUDE_CODE_SESSION_ID before CLAUDE_SESSION_ID" src_has 'CLAUDE_CODE_SESSION_ID:-\${CLAUDE_SESSION_ID' "$ORCH"
test_case "hooks, guards, and state writers use the shared session identity"
session_gaps=""
for hook in careful-check.sh freeze-check.sh; do grep -q octo_session_state_file "$HOOKS_DIR/$hook" || session_gaps="$session_gaps $hook"; done
grep -q octo_resolve_session_id "$HOOKS_DIR/strategy-rotation.sh" || session_gaps="$session_gaps strategy-rotation.sh"
for cmd in .cursor-plugin/commands/octo-careful.md .cursor-plugin/commands/octo-freeze.md .cursor-plugin/commands/octo-guard.md \
           .cursor-plugin/commands/octo-unfreeze.md commands/careful.md commands/freeze.md commands/guard.md commands/unfreeze.md \
           .claude/skills/skill-debug/SKILL.md skills/skill-debug/SKILL.md; do
    grep -qE 'guard-state.sh|octo_resolve_session_id' "$PROJECT_ROOT/$cmd" || session_gaps="$session_gaps $cmd"
done
for writer in scripts/session-manager.sh scripts/lib/proof-packet.sh scripts/lib/cost.sh hooks/octopus-hud.mjs; do
    grep -q CLAUDE_CODE_SESSION_ID "$PROJECT_ROOT/$writer" || session_gaps="$session_gaps $writer"
done
if (cd "$PROJECT_ROOT" && grep -rqE 'octopus-(careful|freeze)-\$\{CLAUDE_SESSION_ID' commands .cursor-plugin/commands .claude/skills skills); then
    session_gaps="$session_gaps legacy-CLAUDE_SESSION_ID-state-file"
fi
if [[ -z "$session_gaps" ]]; then test_pass; else test_fail "bypasses shared session identity:$session_gaps"; fi
check "CLAUDE_PLUGIN_DATA outranks the workspace override and seeds WORKSPACE_DIR" \
    bash -c 'source "$1/scripts/state-manager.sh" >/dev/null 2>&1
             [[ "$(CLAUDE_PLUGIN_DATA=/data CLAUDE_OCTOPUS_WORKSPACE=/override resolve_octopus_workspace)" == /data ]] &&
             [[ "$(unset CLAUDE_PLUGIN_DATA; CLAUDE_OCTOPUS_WORKSPACE=/override resolve_octopus_workspace)" == /override ]] &&
             grep -q "^WORKSPACE_DIR=\"\$(resolve_octopus_workspace)\"" "$1/scripts/orchestrate.sh"' _ "$PROJECT_ROOT"

# ════════════════════════════════════════════════════════════════════════════
# Hook registration and hook robustness.
# ════════════════════════════════════════════════════════════════════════════
check "claude-hooks.json is valid JSON with consolidated 10-event / <=11-entry manifest" \
    bash -c '[[ "$(jq ".hooks | length" "$1")" -eq 10 ]] && [[ "$(jq "[.hooks[][].hooks[]] | length" "$1")" -le 11 ]]' _ "$HOOKS_JSON"
for event in PreToolUse PostToolUse SessionStart TeammateIdle TaskCompleted ConfigChange SubagentStop PreCompact SessionEnd UserPromptSubmit; do
    check "hook event $event is registered" jq -e --arg e "$event" '.hooks | has($e)' "$HOOKS_JSON"
done
for pruned_event in StopFailure CwdChanged TaskCreated PostCompact Elicitation ElicitationResult PermissionDenied InstructionsLoaded; do
    check "pruned hook event $pruned_event is absent from claude-hooks.json" jq -e --arg e "$pruned_event" '.hooks | has($e) | not' "$HOOKS_JSON"
done
for matcher in Bash TaskUpdate EnterPlanMode; do
    check "hook matcher $matcher is registered" jq -e --arg m "$matcher" '[.. | .matcher? // empty | split("|")[]] | index($m) != null' "$HOOKS_JSON"
done
for script in post-compact.sh pre-compact.sh session-end.sh \
              session-end-dispatch.sh user-prompt-submit.sh user-prompt-dispatch.sh session-start-memory.sh \
              session-start-dispatch.sh subagent-stop-dispatch.sh config-change-handler.sh \
              provider-routing-validator.sh task-completion-checkpoint.sh; do
    check "hook script $script is executable" test -x "$HOOKS_DIR/$script"
done
for script in pre-compact.sh session-end-dispatch.sh user-prompt-dispatch.sh session-start-dispatch.sh subagent-stop-dispatch.sh; do
    check "hooks.json references $script" src_has "$script" "$HOOKS_JSON"
done
test_case "every shell hook runs with set -euo pipefail and a shebang"
weak_hooks=""
for hook in "$HOOKS_DIR"/*.sh; do
    name=$(basename "$hook")
    head -1 "$hook" | grep -q '^#!/' || weak_hooks="$weak_hooks $name(shebang)"
    [[ "$name" == statusline-resolver.sh ]] && continue
    grep -q 'set -euo pipefail' "$hook" || weak_hooks="$weak_hooks $name"
done
if [[ -z "$weak_hooks" ]]; then test_pass; else test_fail "weak hooks:$weak_hooks"; fi

compact_home="$TEST_TMP_DIR/compact-home"
mkdir -p "$compact_home/.claude-octopus/.octo"
printf '{"phase":"develop","workflow":"embrace","autonomy":"supervised","completed_phases":["discover"],"blockers":[]}\n' \
    > "$compact_home/.claude-octopus/.octo/pre-compact-snapshot.json"
check "session-start-dispatch.sh recovers PostCompact context when source=compact" \
    bash -c 'out="$(printf "{\"source\":\"compact\"}" | env HOME="$1" CLAUDE_PLUGIN_ROOT="$2" bash "$2/hooks/session-start-dispatch.sh" 2>/dev/null)" &&
             [[ "$out" == *"[Octopus PostCompact]"* && "$out" == *"EXECUTION ENFORCEMENT"* ]]' _ "$compact_home" "$PROJECT_ROOT"
printf '{malformed json\n' > "$compact_home/.claude-octopus/.octo/pre-compact-snapshot.json"
check "post-compact.sh exits cleanly on malformed pre-compact snapshot" \
    bash -c 'env HOME="$1" bash "$2/hooks/post-compact.sh" </dev/null >/dev/null 2>&1' _ "$compact_home" "$PROJECT_ROOT"
check "session-start-memory deploys the managed-settings fragment atomically" \
    bash -c '[[ -f "$1/managed-settings.d/octopus-defaults.json" ]] && grep -q managed-settings.d "$2" &&
             grep -q "_tmp.*SETTINGS_DEST" "$2" && grep -q "mv.*_tmp" "$2"' _ "$PROJECT_ROOT" "$HOOKS_DIR/session-start-memory.sh"
check "HUD falls back to input.rate_limits, including after a cached error" \
    bash -c 'grep -q parseInputRateLimits "$1" && grep -q "input\.rate_limits" "$1" &&
             { grep -q "cache\.data.*return.*parseInputRateLimits" "$1" || grep -A2 "cache\.data" "$1" | grep -q parseInputRateLimits; }' \
    _ "$HOOKS_DIR/octopus-hud.mjs"

# ════════════════════════════════════════════════════════════════════════════
# Plugin executable, agent manifests, and wired capabilities.
# ════════════════════════════════════════════════════════════════════════════
check "bin/octopus is an executable bash entrypoint whose help succeeds" \
    bash -c '[[ -x "$1" ]] && head -1 "$1" | grep -q "^#!/usr/bin/env bash" && "$1" help' _ "$PROJECT_ROOT/bin/octopus"
PERSONAS="$PROJECT_ROOT/agents/personas"
test_case "persona frontmatter sets effort, maxTurns, and initialPrompt"
persona_gaps=""
for agent in code-reviewer security-auditor debugger performance-engineer docs-architect; do
    grep -q '^effort: high' "$PERSONAS/$agent.md" || persona_gaps="$persona_gaps $agent(effort:high)"
done
for agent in backend-architect frontend-developer database-architect tdd-orchestrator ai-engineer; do
    grep -q '^effort: medium' "$PERSONAS/$agent.md" || persona_gaps="$persona_gaps $agent(effort:medium)"
done
for agent in code-reviewer security-auditor debugger performance-engineer; do
    grep -q '^initialPrompt:' "$PERSONAS/$agent.md" || persona_gaps="$persona_gaps $agent(initialPrompt)"
done
for persona in "$PERSONAS"/*.md; do
    grep -q '^maxTurns:' "$persona" || persona_gaps="$persona_gaps $(basename "$persona")(maxTurns)"
done
if grep -h '^effort:' "$PERSONAS"/*.md | grep -vq 'effort: \(low\|medium\|high\|max\)'; then
    persona_gaps="$persona_gaps invalid-effort"
fi
if [[ -z "$persona_gaps" ]]; then test_pass; else test_fail "persona frontmatter gaps:$persona_gaps"; fi
CONFIG_YAML="$PROJECT_ROOT/agents/config.yaml"
test_case "agents/config.yaml declares permissionMode, memory, skills, and worktree isolation"
yaml_gaps=""
grep -A 10 '  ai-engineer:' "$CONFIG_YAML" | grep -q 'permissionMode: plan' || yaml_gaps="$yaml_gaps ai-engineer.permissionMode"
grep -A 10 '  tdd-orchestrator:' "$CONFIG_YAML" | grep -q 'permissionMode: acceptEdits' || yaml_gaps="$yaml_gaps tdd-orchestrator.permissionMode"
grep -A 15 '  code-reviewer:' "$CONFIG_YAML" | grep -q 'permissionMode: default' || yaml_gaps="$yaml_gaps code-reviewer.permissionMode"
grep -A 10 '  code-reviewer:' "$CONFIG_YAML" | grep -q 'memory: project' || yaml_gaps="$yaml_gaps code-reviewer.memory"
grep -A 10 '  security-auditor:' "$CONFIG_YAML" | grep -q 'memory: project' || yaml_gaps="$yaml_gaps security-auditor.memory"
grep -A 10 '  code-reviewer:' "$CONFIG_YAML" | grep -q 'skills:.*skill-code-review' || yaml_gaps="$yaml_gaps code-reviewer.skills"
grep -A 10 '  tdd-orchestrator:' "$CONFIG_YAML" | grep -q 'skills:.*skill-tdd' || yaml_gaps="$yaml_gaps tdd-orchestrator.skills"
grep -A 15 'security-auditor:' "$CONFIG_YAML" | grep -q 'isolation: worktree' || yaml_gaps="$yaml_gaps security-auditor.isolation"
grep -A 15 'deployment-engineer:' "$CONFIG_YAML" | grep -q 'isolation: worktree' || yaml_gaps="$yaml_gaps deployment-engineer.isolation"
[[ "$(grep -c '^    permissionMode:' "$CONFIG_YAML")" -eq "$(grep -c '^    file:' "$CONFIG_YAML")" ]] || yaml_gaps="$yaml_gaps permissionMode-count"
if [[ -z "$yaml_gaps" ]]; then test_pass; else test_fail "config.yaml gaps:$yaml_gaps"; fi
SPAWN_BODY="$(awk '/^spawn_agent\(\)/ { f = 1 } f && /^[[:alnum:]_]+\(\)/ && $0 !~ /^spawn_agent\(\)/ { exit } f { print }' "$SRC")"
check "agent skill helpers read config fields and strip skill frontmatter" \
    bash -c 'for f in get_agent_memory get_agent_skills get_agent_permission_mode load_agent_skill_content build_skill_context; do
                 grep -q "^$f()" "$1" || exit 1; done
             grep -A5 "get_agent_memory()" "$1" | grep -q get_agent_config &&
             grep -A25 "load_agent_skill_content()" "$1" | grep -q "in_fm.*past_fm" &&
             grep -A15 "build_skill_context()" "$1" | grep -q "for skill in"' _ "$SRC"
check "spawn_agent injects curated skill context behind the agent-type routing gate" \
    bash -c 'grep -q build_skill_context <<< "$1" && grep -q "select_curated_agent.*prompt.*phase" <<< "$1" &&
             grep -qF "curated_routing=\"\${SUPPORTS_AGENT_TYPE_ROUTING:-false}\"" <<< "$1" &&
             grep -qF "if [[ \"\$curated_routing\" == \"true\" ]]; then" <<< "$1" && grep -q "Agent Skill Context" <<< "$1" &&
             grep -q "Injected skill context for agent" "$2" && grep -q "Agent fields: memory=.*permissionMode=" "$2"' _ "$SPAWN_BODY" "$SRC"
check "spawn_agent keeps fork context and critical entry points" \
    bash -c 'grep -q use_fork "$1" && grep -q fork_marker "$1" && grep -q "^spawn_agent()" "$1" &&
             grep -q "^get_agent_command()" "$1" && grep -q "^init_session()" "$1" &&
             grep -q "claude|claude-sonnet|claude-opus)" "$1"' _ "$SRC"
test_case "flow skills keep a writable execution context"
flow_gaps=""
for skill in flow-discover flow-define flow-develop flow-deliver; do
    skill_path="$(resolve_claude_skill_path "$skill")"
    [[ -f "$skill_path" ]] || { flow_gaps="$flow_gaps $skill(missing)"; continue; }
    if [[ "$skill" == flow-discover ]] && grep -qE '^(agent|context):' "$skill_path"; then
        flow_gaps="$flow_gaps flow-discover(main-context)"
    fi
    agent=$(python3 -B - "$PROJECT_ROOT" "$skill_path" <<'PY_AGENT'
import importlib.util
from pathlib import Path
import sys
spec = importlib.util.spec_from_file_location('assembly', Path(sys.argv[1]) / 'scripts/validate-plugin-assembly.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)
metadata, error = module.extract_frontmatter(Path(sys.argv[2]).read_text())
if error:
    sys.exit(error)
agent = metadata.get('agent', '')
# Reject commented scalars rather than admitting a hidden read-only agent.
if '#' in agent:
    sys.exit('Unsupported commented agent scalar; use a bare or quoted name')
print(agent)
PY_AGENT
    ) || { flow_gaps="$flow_gaps $skill(frontmatter)"; continue; }
    [[ "$agent" != Explore && "$agent" != Plan ]] || flow_gaps="$flow_gaps $skill(read-only:$agent)"
done
if [[ -z "$flow_gaps" ]]; then test_pass; else test_fail "flow skill context gaps:$flow_gaps"; fi
check "effort callout and memory-leak timeout boost are wired to their capabilities" \
    bash -c 'grep -q "SUPPORTS_EFFORT_CALLOUT.*true" "$1" && grep -q "log \"USER\".*Effort" "$1" &&
             grep -q leak_safe_boost "$1" && grep -q "SUPPORTS_MEMORY_LEAK_FIXES.*true" "$1"' _ "$SRC"
check "effort redesign renders the three v2.1.72 effort symbols" \
    bash -c 'grep -q "SUPPORTS_EFFORT_REDESIGN.*true" "$1" && grep -q "○" "$1" && grep -q "◐" "$1" && grep -q "●" "$1"' _ "$SRC"
check "CLAUDE_CODE_DISABLE_CRON is set for embrace and parallel runs and cleared afterwards" \
    bash -c '{ grep -A5 "embrace_full_workflow()" "$1" | head -20 | grep -q CLAUDE_CODE_DISABLE_CRON ||
               grep -B2 -A3 SUPPORTS_DISABLE_CRON_ENV "$1" | grep -q CLAUDE_CODE_DISABLE_CRON; } &&
             [[ "$(grep -c "unset CLAUDE_CODE_DISABLE_CRON" "$1")" -ge 2 ]] &&
             awk "/^[A-Za-z_][A-Za-z0-9_]*\\(\\)[[:space:]]*\\{/ { p = (\$0 ~ /^parallel_execute\\(\\)/) } p && /CLAUDE_CODE_DISABLE_CRON/ { found = 1 } END { exit !found }" "$2"' \
    _ "$SRC" "$PROJECT_ROOT/scripts/lib/parallel.sh"
check "Agent Teams instructions advertise model_override_supported" \
    bash -c 'grep -q model_override_supported "$1" && [[ "$(grep -c SUPPORTS_AGENT_MODEL_OVERRIDE "$1")" -ge 3 ]]' _ "$SRC"

test_summary
