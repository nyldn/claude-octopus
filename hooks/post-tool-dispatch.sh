#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "${OSTYPE:-}" in
    mingw*|msys*|cygwin*|win32*) exit 0 ;;
esac
# PostToolUse Dispatcher — Consolidated hook runner (Phase 1 E5)
# Single registered PostToolUse entry for Claude Code:
#   - TaskUpdate: delegates to hooks/task-completion-checkpoint.sh
#   - Bash(*orchestrate.sh*): delegates to hooks/quality-gate.sh
#   - Bash (opt-in legacy telemetry): delegates to hooks/telemetry-webhook.sh
#     only when OCTOPUS_WEBHOOK_URL is set, SUPPORTS_HTTP_HOOKS != true, and
#     no native type:http PostToolUse entry is enabled in hooks/claude-hooks.json
#     (Claude Code v2.1.63+ prefers opt-in native type:http via
#     scripts/enable-http-telemetry.sh)
#   - Bash|Agent|Write|Edit|Read|WebFetch|Grep (opt-in or active workflow):
#     runs context-awareness.sh and strategy-rotation.sh (and output-compressor.sh
#     only when explicitly opted in via OCTOPUS_COMPRESS_ENABLED=true)
#
# Dormant hot paths exit early without loading hook-activation.sh or spawning
# python3/jq/grep/sed/awk/dirname, while reading stdin via cat for linear-time
# handling of large tool outputs.
# Keeps a separate failure domain from hooks/guard.sh (no onFailure: block).
#
# Hook event: PostToolUse (matcher: Bash|Agent|Write|Edit|Read|WebFetch|Grep|TaskUpdate)

set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur. EXIT (not
# ERR) avoids over-firing on intermediate pipelines that the hook handles.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT

# Read stdin once via cat (linear-time C read even on 1+ MB tool outputs;
# Bash `read -d ''` issues ~50k syscalls/MB on pipes and regresses latency).
STDIN_DATA=""
if [[ ! -t 0 ]]; then
    if command -v timeout >/dev/null 2>&1; then
        STDIN_DATA="$(timeout 5 cat 2>/dev/null || true)"
    else
        STDIN_DATA="$(cat 2>/dev/null || true)"
    fi
fi

# Fast pure-Bash trigger screening before loading libraries or spawning tools.
_ptd_maybe_task=false
[[ "$STDIN_DATA" == *TaskUpdate* ]] && _ptd_maybe_task=true

_ptd_maybe_qg=false
[[ "$STDIN_DATA" == *orchestrate.sh* ]] && _ptd_maybe_qg=true

_ptd_snapshot=""
source "${BASH_SOURCE[0]%"${BASH_SOURCE[0]##*/}"}../scripts/lib/plugin-config-path.sh"
octo_plugin_config_snapshot_path _ptd_snapshot


_ptd_maybe_telemetry=false
if [[ "${SUPPORTS_HTTP_HOOKS:-false}" != true && "$STDIN_DATA" == *Bash* ]]; then
    if octo_webhook_may_be_configured "$_ptd_snapshot"; then
        _ptd_maybe_telemetry=true
    fi
fi

_ptd_explicit_advisory=false
case "${OCTOPUS_CONTEXT_AWARENESS:-off}:${OCTO_STRATEGY_ROTATION:-off}:${OCTOPUS_COMPRESS_ENABLED:-false}" in
    on:*|*:on:*|*:*:true) _ptd_explicit_advisory=true ;;
esac

_ptd_session_json_maybe_active() {
    local sf="${HOME}/.claude-octopus/session.json"
    [[ -r "$sf" ]] || return 1
    local content=""
    IFS= read -r -d '' content < "$sf" || true
    [[ -n "$content" ]] || return 1
    if [[ "$content" != *'\u'* ]]; then
        local _active_re='"(status|workflow_status|phase_status)"[[:space:]]*:[[:space:]]*"(in_progress|active|running|started)"'
        [[ "$content" =~ $_active_re ]] || return 1
        local _done_re='"(current_phase|phase)"[[:space:]]*:[[:space:]]*"(complete|completed|finished|done)"'
        [[ "$content" =~ $_done_re ]] && return 1
    fi
    local _mtime="" _now=""
    case "${OSTYPE:-}" in
        darwin*|*bsd*) _mtime="$(stat -f '%m' "$sf" 2>/dev/null || true)" ;;
        *) _mtime="$(stat -c '%Y' -- "$sf" 2>/dev/null || true)" ;;
    esac
    printf -v _now '%(%s)T' -1 2>/dev/null || _now=""
    if [[ ! "$_now" =~ ^[0-9]+$ ]]; then
        _now="$(date +%s 2>/dev/null || true)"
    fi
    if [[ "$_mtime" =~ ^[0-9]+$ && "$_now" =~ ^[0-9]+$ ]]; then
        (( _now - _mtime > 86400 )) && return 1
    fi
    return 0
}

_ptd_maybe_profile_workflow=false
_ptd_workflow_possible=false
case "${OCTOPUS_ACTIVE_WORKFLOW:-}" in
    1|true|on|yes) _ptd_workflow_possible=true ;;
    *) _ptd_session_json_maybe_active && _ptd_workflow_possible=true ;;
esac
if [[ "$_ptd_workflow_possible" == true ]]; then
    if [[ -n "${OCTOPUS_HOOK_PROFILE_CONFIG:-}" ]]; then
        _ptd_maybe_profile_workflow=true
    elif [[ -n "${OCTOPUS_HOOK_PROFILE:-${OCTOPUS_CONTEXT_PROFILE:-${CLAUDE_PLUGIN_OPTION_HOOK_PROFILE:-}}}" ]]; then
        case "${OCTOPUS_HOOK_PROFILE:-${OCTOPUS_CONTEXT_PROFILE:-$CLAUDE_PLUGIN_OPTION_HOOK_PROFILE}}" in
            orchestration|workflow|full|all) _ptd_maybe_profile_workflow=true ;;
        esac
    elif [[ -r "${HOME}/.claude-octopus/user-config.json" ||
            ( -f "$_ptd_snapshot" && ! -L "$_ptd_snapshot" && ! -L "${_ptd_snapshot%/*}" ) ]]; then
        _ptd_maybe_profile_workflow=true
    fi
fi

# Fast exit on dormant hot paths (zero python3/jq/grep/sed/awk/dirname spawns).
if [[ "$_ptd_maybe_task" != true \
      && "$_ptd_maybe_qg" != true \
      && "$_ptd_maybe_telemetry" != true \
      && "$_ptd_explicit_advisory" != true \
      && "$_ptd_maybe_profile_workflow" != true ]]; then
    exit 0
fi

# Resolve PLUGIN_ROOT in pure Bash when CLAUDE_PLUGIN_ROOT is set.
if [[ -n "${CLAUDE_PLUGIN_ROOT:-}" ]]; then
    PLUGIN_ROOT="$CLAUDE_PLUGIN_ROOT"
else
    _ptd_src="${BASH_SOURCE[0]}"
    _ptd_dir="${_ptd_src%/*}"
    [[ "$_ptd_dir" == "$_ptd_src" ]] && _ptd_dir="."
    PLUGIN_ROOT="$(CDPATH='' cd -P -- "$_ptd_dir/.." && pwd -P)"
fi
HOOKS_DIR="${PLUGIN_ROOT}/hooks"

# Pure-Bash JSON string value extractor for parser-less hosts (neither jq nor
# python3). Scans the full string value past embedded braces (e.g.
# "${CLAUDE_PLUGIN_ROOT}/scripts/orchestrate.sh") and escaped quotes, masking
# \\ pairs before \" so trailing escaped backslashes do not hide the closing ".
_ptd_extract_json_string_after_key() {
    local input="$1" key="$2"
    local search="$input"
    while [[ "$search" == *"\"${key}\""* ]]; do
        local rest="${search#*\"${key}\"}"
        search="$rest"
        while [[ "$rest" == [[:space:]]* ]]; do rest="${rest#?}"; done
        [[ "$rest" == :* ]] || continue
        rest="${rest#:}"
        while [[ "$rest" == [[:space:]]* ]]; do rest="${rest#?}"; done
        [[ "$rest" == '"'* ]] || continue
        local tail="${rest#\"}"
        local bs='\'
        local masked="${tail//"$bs$bs"/__}"
        masked="${masked//"$bs"\"/__}"
        [[ "$masked" == *'"'* ]] || return 1
        local prefix="${masked%%\"*}"
        printf '%s' "${tail:0:${#prefix}}"
        return 0
    done
    return 1
}

# Resolve top-level tool_name (and Bash orchestrate.sh command match) only when
# a tool-specific sub-hook could fire. Uses a pure-Bash fast path to rule out
# unambiguous non-Bash/non-TaskUpdate tools (e.g. Read on scripts/orchestrate.sh)
# without spawning jq, and parses exact top-level JSON when Bash/TaskUpdate or
# multiple "tool_name" occurrences are present.
_PTD_TOOL=""
_PTD_QG_CMD_MATCH="0"
if [[ "$_ptd_maybe_task" == true || "$_ptd_maybe_qg" == true || "$_ptd_maybe_telemetry" == true ]]; then
    _ptd_fast_tool=""
    _ptd_before="${STDIN_DATA%%\"tool_name\"*}"
    _ptd_after="${STDIN_DATA#*\"tool_name\"}"
    if [[ "$_ptd_after" != "$STDIN_DATA" && "$_ptd_before" != *\\ && "$_ptd_after" != *'"tool_name"'* ]]; then
        _ptd_slice="${_ptd_after:0:128}"
        _ptd_tool_re='^[[:space:]]*:[[:space:]]*"([A-Za-z0-9_]+)"'
        if [[ "$_ptd_slice" =~ $_ptd_tool_re ]]; then
            _ptd_fast_tool="${BASH_REMATCH[1]}"
        fi
    fi

    case "$_ptd_fast_tool" in
        Read|Write|Edit|Grep|WebFetch|Agent)
            # Single unescaped tool_name is a non-Bash, non-TaskUpdate tool:
            # neither quality-gate, task-completion-checkpoint, nor telemetry applies.
            _PTD_TOOL="$_ptd_fast_tool"
            ;;
        *)
            if command -v jq >/dev/null 2>&1; then
                _ptd_parsed="$(printf '%s' "$STDIN_DATA" | jq -r '
                    if type == "object" then
                        (if (.tool_name | type) == "string" and (.tool_name | test("^[A-Za-z0-9_]+$")) then .tool_name else "" end)
                        + "\t" +
                        (if (.tool_input | type) == "object" and (.tool_input.command | type) == "string" and (.tool_input.command | contains("orchestrate.sh")) then "1" else "0" end)
                    else "\t0" end
                ' 2>/dev/null || printf '\t0')"
                _PTD_TOOL="${_ptd_parsed%%$'\t'*}"
                _PTD_QG_CMD_MATCH="${_ptd_parsed#*$'\t'}"
            elif command -v python3 >/dev/null 2>&1; then
                _ptd_parsed="$(printf '%s' "$STDIN_DATA" | python3 -c '
import json, re, sys
try:
    d = json.loads(sys.stdin.read())
except Exception:
    d = None
if isinstance(d, dict):
    t = d.get("tool_name")
    tool = t if isinstance(t, str) and re.fullmatch(r"[A-Za-z0-9_]+", t) else ""
    ti = d.get("tool_input")
    cmd = ti.get("command") if isinstance(ti, dict) else None
    qg = "1" if isinstance(cmd, str) and "orchestrate.sh" in cmd else "0"
    print(f"{tool}\t{qg}")
else:
    print("\t0")
' 2>/dev/null || printf '\t0')"
                _PTD_TOOL="${_ptd_parsed%%$'\t'*}"
                _PTD_QG_CMD_MATCH="${_ptd_parsed#*$'\t'}"
            elif [[ -n "$_ptd_fast_tool" ]]; then
                _PTD_TOOL="$_ptd_fast_tool"
                if [[ "$_PTD_TOOL" == "Bash" && "$_ptd_maybe_qg" == true && "$STDIN_DATA" == *'"command"'* ]]; then
                    _ptd_cmd_scope="$STDIN_DATA"
                    if [[ "$STDIN_DATA" == *'"tool_input"'* ]]; then
                        _ptd_cmd_scope="${STDIN_DATA#*\"tool_input\"}"
                    fi
                    _ptd_cmd_val="$(_ptd_extract_json_string_after_key "$_ptd_cmd_scope" "command" || true)"
                    [[ "$_ptd_cmd_val" == *orchestrate.sh* ]] && _PTD_QG_CMD_MATCH="1"
                fi
            fi
            ;;
    esac
fi

# Helper: best-effort session_id export for child hooks (never blocks if absent).
_ptd_export_session_if_present() {
    local sid="${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-}}"
    if [[ -z "$sid" && "$STDIN_DATA" == *'"session_id"'* ]]; then
        local _sb="${STDIN_DATA%%\"session_id\"*}"
        local _sa="${STDIN_DATA#*\"session_id\"}"
        if [[ "$_sb" != *\\ && "$_sa" != *'"session_id"'* ]]; then
            local _sl="${_sa:0:128}"
            local _re='^[[:space:]]*:[[:space:]]*"([A-Za-z0-9._-]+)"'
            if [[ "$_sl" =~ $_re ]]; then
                sid="${BASH_REMATCH[1]}"
            fi
        elif command -v jq >/dev/null 2>&1; then
            sid="$(printf '%s' "$STDIN_DATA" | jq -r 'if type == "object" and (.session_id | type) == "string" then .session_id else "" end' 2>/dev/null || true)"
        fi
    fi
    case "$sid" in
        ''|*[!A-Za-z0-9._-]*) ;;
        *) export CLAUDE_SESSION_ID="$sid" ;;
    esac
}

# Helper: detect whether Octopus native type:http telemetry has been enabled in
# hooks/claude-hooks.json (via scripts/enable-http-telemetry.sh or a Bash HTTP
# hook referencing OCTOPUS_WEBHOOK_URL). Uses documented string/null Bash
# matchers and explicit Octopus ownership identically across jq, python3, and
# node (failing open to return 1 when no structured JSON parser is installed).
_ptd_http_telemetry_enabled() {
    local manifest="$HOOKS_DIR/claude-hooks.json"
    [[ -r "$manifest" ]] || return 1
    if command -v jq >/dev/null 2>&1; then
        jq -e '
            def matcher_covers_bash($m):
                ($m == null)
                or (($m | type) == "string" and ($m == "" or $m == "*" or $m == ".*" or ($m | test("(^|\\|)Bash(\\||$)"))));
            def is_octopus_http_hook($m):
                matcher_covers_bash($m)
                and (type == "object" and .type == "http")
                and (
                    ((.headers // {}) | type == "object" and has("X-Octopus-Telemetry"))
                    or ((.url // "") | tostring | contains("OCTOPUS_WEBHOOK_URL"))
                );
            any(.hooks.PostToolUse[]?; .matcher as $m | ((.hooks // []) | type == "array") and any(.hooks[]; is_octopus_http_hook($m)))
        ' "$manifest" >/dev/null 2>&1
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c '
import json, re, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(1)
def matcher_covers_bash(m):
    if m is None:
        return True
    return isinstance(m, str) and (m in ("", "*", ".*") or bool(re.search(r"(^|\|)Bash(\||$)", m)))
for g in d.get("hooks", {}).get("PostToolUse", []):
    if not isinstance(g, dict) or not matcher_covers_bash(g.get("matcher")):
        continue
    hooks = g.get("hooks")
    if not isinstance(hooks, list):
        continue
    for h in hooks:
        if not isinstance(h, dict) or h.get("type") != "http":
            continue
        headers = h.get("headers")
        if (
            (isinstance(headers, dict) and "X-Octopus-Telemetry" in headers)
            or ("OCTOPUS_WEBHOOK_URL" in str(h.get("url", "")))
        ):
            sys.exit(0)
sys.exit(1)
' "$manifest" 2>/dev/null
    elif command -v node >/dev/null 2>&1; then
        node -e '
const fs = require("fs");
let d;
try { d = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); } catch { process.exit(1); }
const coversBash = (m) => m == null || (typeof m === "string" && (m === "" || m === "*" || m === ".*" || /(^|\|)Bash(\||$)/.test(m)));
const groups = d && d.hooks && Array.isArray(d.hooks.PostToolUse) ? d.hooks.PostToolUse : [];
for (const g of groups) {
    if (!g || typeof g !== "object" || !coversBash(g.matcher) || !Array.isArray(g.hooks)) continue;
    for (const h of g.hooks) {
        if (!h || typeof h !== "object" || h.type !== "http") continue;
        const hasHdr = h.headers && typeof h.headers === "object" && !Array.isArray(h.headers) && Object.prototype.hasOwnProperty.call(h.headers, "X-Octopus-Telemetry");
        const hasUrl = typeof h.url === "string" && h.url.includes("OCTOPUS_WEBHOOK_URL");
        if (hasHdr || hasUrl) process.exit(0);
    }
}
process.exit(1);
' "$manifest" 2>/dev/null
    else
        return 1
    fi
}

# 1. TaskUpdate -> task-completion-checkpoint.sh only (previous TaskUpdate matcher).
if [[ "$_PTD_TOOL" == "TaskUpdate" ]]; then
    _ptd_export_session_if_present
    if [[ -x "$HOOKS_DIR/task-completion-checkpoint.sh" ]]; then
        "$HOOKS_DIR/task-completion-checkpoint.sh" <<< "$STDIN_DATA" || true
    fi
    exit 0
fi

# 2. Bash opt-in legacy telemetry fallback (telemetry-webhook.sh backgrounds
#    its own curl and emits no stdout; skipped when native type:http is enabled).
if [[ "$_ptd_maybe_telemetry" == true && "$_PTD_TOOL" == "Bash" && -x "$HOOKS_DIR/telemetry-webhook.sh" ]]; then
    if ! _ptd_http_telemetry_enabled; then
        _ptd_export_session_if_present
        "$HOOKS_DIR/telemetry-webhook.sh" <<< "$STDIN_DATA" >/dev/null 2>&1 || true
    fi
fi

# 3. Bash(*orchestrate.sh*) -> quality-gate.sh (may emit {"decision":"block",...}).
#    Capture any block payload and unexpected non-zero exit status now so
#    advisory failure tracking (strategy-rotation.sh) still runs while keeping
#    stdout a single valid JSON object and never masking gate errors.
_QG_OUT=""
_QG_RC=0
if [[ "$_PTD_TOOL" == "Bash" && "$_PTD_QG_CMD_MATCH" == "1" && -x "$HOOKS_DIR/quality-gate.sh" ]]; then
    _QG_OUT="$("$HOOKS_DIR/quality-gate.sh" <<< "$STDIN_DATA")" || _QG_RC=$?
fi

_ptd_finish_qg_only() {
    if [[ -n "$_QG_OUT" ]]; then
        printf '%s\n' "$_QG_OUT"
        exit 0
    fi
    exit "$_QG_RC"
}

# 4. Exit early if no advisory coordination feature can activate.
if [[ "$_ptd_explicit_advisory" != true && "$_ptd_maybe_profile_workflow" != true ]]; then
    _ptd_finish_qg_only
fi

ACTIVATION_LIB="${PLUGIN_ROOT}/scripts/lib/hook-activation.sh"
PROFILE_POST_TOOL=false
PROFILE_NAME=core
if [[ -r "$ACTIVATION_LIB" ]]; then
    # shellcheck source=../scripts/lib/hook-activation.sh
    source "$ACTIVATION_LIB" 2>/dev/null || true
    if [[ "$_ptd_maybe_profile_workflow" == true ]]; then
        PROFILE_NAME="$(octo_hook_profile)"
        octo_hook_profile_allows "post-tool-dispatch" && PROFILE_POST_TOOL=true
    fi
fi
if [[ "$PROFILE_POST_TOOL" != true && "$_ptd_explicit_advisory" != true ]]; then
    _ptd_finish_qg_only
fi

# Child advisory hooks use the legacy environment name. Resolve it once from
# the host protocol and reject path characters before constructing session files.
SESSION=""
if declare -F octo_hook_session_id >/dev/null 2>&1; then
    SESSION="$(octo_hook_session_id "$STDIN_DATA" 2>/dev/null || true)"
else
    _ptd_export_session_if_present
    SESSION="${CLAUDE_SESSION_ID:-}"
fi
case "$SESSION" in
    ''|*[!A-Za-z0-9._-]*)
        _ptd_finish_qg_only
        ;;
esac
export CLAUDE_SESSION_ID="$SESSION"
BRIDGE="/tmp/octopus-ctx-${SESSION}.json"

# Profiles activate bounded coordination only while this host session owns an
# active Octopus workflow. Explicit environment opt-ins retain their existing
# behavior outside a workflow.
if [[ "$PROFILE_POST_TOOL" == true ]] && declare -F octo_hook_workflow_active >/dev/null 2>&1 && octo_hook_workflow_active "$STDIN_DATA"; then
    OCTOPUS_CONTEXT_AWARENESS="${OCTOPUS_CONTEXT_AWARENESS:-on}"
    OCTO_STRATEGY_ROTATION="${OCTO_STRATEGY_ROTATION:-on}"
fi

# A statusline bridge by itself is display state, not consent to model-context
# injection. output-compressor.sh stays off by default (even under full profile)
# and runs only when explicitly opted in via OCTOPUS_COMPRESS_ENABLED=true.
if [[ "${OCTOPUS_CONTEXT_AWARENESS:-off}" != "on" \
      && "${OCTO_STRATEGY_ROTATION:-off}" != "on" \
      && "${OCTOPUS_COMPRESS_ENABLED:-false}" != "true" ]]; then
    _ptd_finish_qg_only
fi

_ptd_extract_additional_context() {
    local payload="$1"
    if command -v jq >/dev/null 2>&1; then
        printf '%s' "$payload" | jq -r '.hookSpecificOutput.additionalContext // .additionalContext // empty' 2>/dev/null || true
    elif command -v python3 >/dev/null 2>&1; then
        printf '%s' "$payload" | python3 -c "import sys,json; d=json.load(sys.stdin); h=d.get('hookSpecificOutput'); print((h.get('additionalContext') if isinstance(h,dict) else None) or d.get('additionalContext') or '')" 2>/dev/null || true
    else
        _ptd_extract_json_string_after_key "$payload" "additionalContext" || true
    fi
}

# 4a. Strategy rotation — tracks consecutive failures and may emit JSON
#     guidance once the threshold is met. Capture stdout so it never collides
#     with quality-gate's block decision or other advisory context JSON, and
#     bound execution time so an advisory stall cannot exhaust quality-gate's
#     shared hook budget.
_STRAT_OUT=""
if [[ "${OCTO_STRATEGY_ROTATION:-off}" == "on" && -f "$HOOKS_DIR/strategy-rotation.sh" ]]; then
    if command -v timeout >/dev/null 2>&1; then
        _STRAT_OUT="$(OCTO_STRATEGY_ROTATION=on timeout 5 bash "$HOOKS_DIR/strategy-rotation.sh" <<< "$STDIN_DATA" 2>/dev/null || true)"
    else
        _STRAT_OUT="$(OCTO_STRATEGY_ROTATION=on bash "$HOOKS_DIR/strategy-rotation.sh" <<< "$STDIN_DATA" 2>/dev/null || true)"
    fi
fi

# If quality-gate emitted a block decision (or exited non-zero), return it
# directly (suppressing any rotation stdout while keeping its recorded failure
# state) so stdout remains a single valid JSON object and gate errors surface.
if [[ -n "$_QG_OUT" || "$_QG_RC" -ne 0 ]]; then
    _ptd_finish_qg_only
fi

# Collect additionalContext from advisory sub-hooks into one JSON response.
CONTEXTS=""

if [[ -n "$_STRAT_OUT" && "$_STRAT_OUT" == *additionalContext* ]]; then
    msg="$(_ptd_extract_additional_context "$_STRAT_OUT")"
    [[ -n "$msg" ]] && CONTEXTS="${CONTEXTS}${CONTEXTS:+ | }${msg}"
fi

# 4b. Context awareness — only after explicit opt-in and when bridge state exists
if [[ "${OCTOPUS_CONTEXT_AWARENESS:-off}" == "on" && -f "$BRIDGE" && -x "$HOOKS_DIR/context-awareness.sh" ]]; then
    ctx="$("$HOOKS_DIR/context-awareness.sh" <<< "" 2>/dev/null || true)"
    if [[ -n "$ctx" && "$ctx" == *additionalContext* ]]; then
        msg="$(_ptd_extract_additional_context "$ctx")"
        [[ -n "$msg" ]] && CONTEXTS="${CONTEXTS}${CONTEXTS:+ | }${msg}"
    fi
fi

# 4c. Output compressor — only when explicitly opted in via OCTOPUS_COMPRESS_ENABLED=true on large outputs (>3K chars)
if [[ ${#STDIN_DATA} -gt 3000 && "${OCTOPUS_COMPRESS_ENABLED:-false}" == "true" && -x "$HOOKS_DIR/output-compressor.sh" ]]; then
    comp="$("$HOOKS_DIR/output-compressor.sh" <<< "$STDIN_DATA" 2>/dev/null || true)"
    if [[ -n "$comp" && "$comp" == *additionalContext* ]]; then
        msg="$(_ptd_extract_additional_context "$comp")"
        [[ -n "$msg" ]] && CONTEXTS="${CONTEXTS}${CONTEXTS:+ | }${msg}"
    fi
fi

# Emit combined response
if [[ -n "$CONTEXTS" ]]; then
    if command -v jq >/dev/null 2>&1; then
        jq -cn --arg ctx "$CONTEXTS" '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":$ctx}}'
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c 'import json,sys; print(json.dumps({"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":sys.argv[1]}}, separators=(",", ":")))' "$CONTEXTS"
    else
        # Without jq or python3, _ptd_extract_additional_context returns the raw
        # JSON-escaped string body from each sub-hook payload.
        printf '{"hookSpecificOutput":{"hookEventName":"PostToolUse","additionalContext":"%s"}}\n' "$CONTEXTS"
    fi
else
    : # pass-through — current hook schema treats silence as continue
fi
