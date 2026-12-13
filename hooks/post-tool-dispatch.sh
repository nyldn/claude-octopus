#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) exit 0 ;;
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
#     runs context-awareness.sh, strategy-rotation.sh, and output-compressor.sh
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

_ptd_maybe_telemetry=false
if [[ -n "${OCTOPUS_WEBHOOK_URL:-}" && "${SUPPORTS_HTTP_HOOKS:-false}" != "true" ]]; then
    _ptd_maybe_telemetry=true
fi

_ptd_explicit_advisory=false
case "${OCTOPUS_CONTEXT_AWARENESS:-off}:${OCTO_STRATEGY_ROTATION:-off}:${OCTOPUS_COMPRESS_ENABLED:-false}" in
    on:*|*:on:*|*:*:true) _ptd_explicit_advisory=true ;;
esac

_ptd_maybe_profile_workflow=false
_ptd_workflow_possible=false
case "${OCTOPUS_ACTIVE_WORKFLOW:-}" in
    1|true|on|yes) _ptd_workflow_possible=true ;;
    *) [[ -r "${HOME}/.claude-octopus/session.json" ]] && _ptd_workflow_possible=true ;;
esac
if [[ "$_ptd_workflow_possible" == true ]]; then
    if [[ -n "${OCTOPUS_HOOK_PROFILE_CONFIG:-}" ]]; then
        _ptd_maybe_profile_workflow=true
    elif [[ -n "${OCTOPUS_HOOK_PROFILE:-}" ]]; then
        case "$OCTOPUS_HOOK_PROFILE" in
            orchestration|workflow|full|all) _ptd_maybe_profile_workflow=true ;;
        esac
    elif [[ -n "${OCTOPUS_CONTEXT_PROFILE:-}" ]]; then
        case "$OCTOPUS_CONTEXT_PROFILE" in
            orchestration|workflow|full|all) _ptd_maybe_profile_workflow=true ;;
        esac
    elif [[ -r "${HOME}/.claude-octopus/user-config.json" ]]; then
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
# hook referencing OCTOPUS_WEBHOOK_URL). Uses the same per-hook ownership
# predicate as scripts/enable-http-telemetry.sh across jq, python3, and POSIX
# awk so Write-only or unrelated third-party HTTP hooks never suppress Octopus
# legacy Bash telemetry fallback.
_ptd_http_telemetry_enabled() {
    local manifest="$HOOKS_DIR/claude-hooks.json"
    [[ -r "$manifest" ]] || return 1
    if command -v jq >/dev/null 2>&1; then
        jq -e '
            def matcher_covers_bash($m):
                ($m == null)
                or (($m | type) == "string" and ($m == "" or $m == "*" or $m == ".*" or ($m | test("(^|\\|)Bash(\\||$)"))))
                or (($m | type) == "object" and $m.tool == "Bash");
            def is_octopus_http_hook($m; $group_len):
                matcher_covers_bash($m)
                and (type == "object" and .type == "http")
                and (
                    ((.headers // {}) | type == "object" and has("X-Octopus-Telemetry"))
                    or ((.url // "") | tostring | contains("OCTOPUS_WEBHOOK_URL"))
                    or ((.allowedEnvVars // []) | type == "array" and (index("OCTOPUS_WEBHOOK_URL") != null))
                    or ($group_len == 1 and ($m | type) == "object" and $m.tool == "Bash" and $m.pattern == "orchestrate\\.sh.*(probe|grasp|tangle|ink|embrace)")
                );
            any(.hooks.PostToolUse[]?; .matcher as $m | ((.hooks // []) | type == "array") and ((.hooks | length) as $group_len | any(.hooks[]; is_octopus_http_hook($m; $group_len))))
        ' "$manifest" >/dev/null 2>&1
    elif command -v python3 >/dev/null 2>&1; then
        python3 -c '
import json, re, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    sys.exit(1)
LEGACY_PATTERN = r"orchestrate\.sh.*(probe|grasp|tangle|ink|embrace)"
def matcher_covers_bash(m):
    if m is None:
        return True
    if isinstance(m, str):
        return m in ("", "*", ".*") or bool(re.search(r"(^|\|)Bash(\||$)", m))
    return isinstance(m, dict) and m.get("tool") == "Bash"
for g in d.get("hooks", {}).get("PostToolUse", []):
    if not isinstance(g, dict):
        continue
    m = g.get("matcher")
    if not matcher_covers_bash(m):
        continue
    hooks = g.get("hooks")
    if not isinstance(hooks, list):
        continue
    group_len = len(hooks)
    for h in hooks:
        if not isinstance(h, dict) or h.get("type") != "http":
            continue
        headers = h.get("headers")
        allowed = h.get("allowedEnvVars")
        is_octo = (
            (isinstance(headers, dict) and "X-Octopus-Telemetry" in headers)
            or ("OCTOPUS_WEBHOOK_URL" in str(h.get("url", "")))
            or (isinstance(allowed, list) and "OCTOPUS_WEBHOOK_URL" in allowed)
            or (group_len == 1 and isinstance(m, dict) and m.get("tool") == "Bash" and m.get("pattern") == LEGACY_PATTERN)
        )
        if is_octo:
            sys.exit(0)
sys.exit(1)
' "$manifest" 2>/dev/null
    elif command -v awk >/dev/null 2>&1; then
        awk '
function skip_ws(s, p, n,   c) {
    while (p <= n) {
        c = substr(s, p, 1)
        if (c == " " || c == "\t" || c == "\r" || c == "\n") p++
        else break
    }
    return p
}
function skip_str(s, p, n,   c) {
    p++
    while (p <= n) {
        c = substr(s, p, 1)
        if (c == "\\") { p += 2; continue }
        if (c == "\"") return p + 1
        p++
    }
    return n + 1
}
function extract_balanced(s, p, n, open_c, close_c,   depth, c, start) {
    start = p
    depth = 0
    while (p <= n) {
        c = substr(s, p, 1)
        if (c == "\"") { p = skip_str(s, p, n); continue }
        if (c == open_c) depth++
        else if (c == close_c) {
            depth--
            if (depth == 0) return substr(s, start, p - start + 1)
        }
        p++
    }
    return ""
}
function skip_value(s, p, n,   c, blk) {
    c = substr(s, p, 1)
    if (c == "\"") return skip_str(s, p, n)
    if (c == "{") {
        blk = extract_balanced(s, p, n, "{", "}")
        return (blk == "") ? (n + 1) : (p + length(blk))
    }
    if (c == "[") {
        blk = extract_balanced(s, p, n, "[", "]")
        return (blk == "") ? (n + 1) : (p + length(blk))
    }
    while (p <= n) {
        c = substr(s, p, 1)
        if (c == "," || c == "}" || c == "]" || c == " " || c == "\t" || c == "\r" || c == "\n") break
        p++
    }
    return p
}
function obj_has_key(obj, target,   n, p, c, kstart, key, nextp) {
    n = length(obj)
    p = 2
    while (p <= n) {
        p = skip_ws(obj, p, n)
        c = substr(obj, p, 1)
        if (c == "}") break
        if (c == ",") { p++; continue }
        if (c != "\"") return 0
        kstart = p + 1
        p = skip_str(obj, p, n)
        key = substr(obj, kstart, p - 1 - kstart)
        p = skip_ws(obj, p, n)
        if (substr(obj, p, 1) != ":") return 0
        if (key == target) return 1
        p = skip_ws(obj, p + 1, n)
        nextp = skip_value(obj, p, n)
        if (nextp <= p) return 0
        p = nextp
    }
    return 0
}
function arr_has_exact_str(arr, target,   n, p, c, vstart, val, nextp) {
    n = length(arr)
    p = 2
    while (p <= n) {
        p = skip_ws(arr, p, n)
        c = substr(arr, p, 1)
        if (c == "]") break
        if (c == ",") { p++; continue }
        if (c == "\"") {
            vstart = p + 1
            p = skip_str(arr, p, n)
            val = substr(arr, vstart, p - 1 - vstart)
            if (val == target) return 1
        } else {
            nextp = skip_value(arr, p, n)
            if (nextp <= p) return 0
            p = nextp
        }
    }
    return 0
}
function check_hook(hobj, allow_legacy,   n, p, c, kstart, key, vstart, val, nextp, is_http, has_octo) {
    n = length(hobj)
    p = 2
    is_http = 0
    has_octo = 0
    while (p <= n) {
        p = skip_ws(hobj, p, n)
        c = substr(hobj, p, 1)
        if (c == "}") break
        if (c == ",") { p++; continue }
        if (c != "\"") return 0
        kstart = p + 1
        p = skip_str(hobj, p, n)
        key = substr(hobj, kstart, p - 1 - kstart)
        p = skip_ws(hobj, p, n)
        if (substr(hobj, p, 1) != ":") return 0
        p = skip_ws(hobj, p + 1, n)
        c = substr(hobj, p, 1)
        if (c == "\"") {
            vstart = p + 1
            p = skip_str(hobj, p, n)
            val = substr(hobj, vstart, p - 1 - vstart)
            if (key == "type" && val == "http") is_http = 1
            else if (key == "url" && index(val, "OCTOPUS_WEBHOOK_URL") > 0) has_octo = 1
        } else if (c == "{") {
            val = extract_balanced(hobj, p, n, "{", "}")
            if (val == "") return 0
            p += length(val)
            if (key == "headers" && obj_has_key(val, "X-Octopus-Telemetry")) has_octo = 1
        } else if (c == "[") {
            val = extract_balanced(hobj, p, n, "[", "]")
            if (val == "") return 0
            p += length(val)
            if (key == "allowedEnvVars" && arr_has_exact_str(val, "OCTOPUS_WEBHOOK_URL")) has_octo = 1
        } else {
            nextp = skip_value(hobj, p, n)
            if (nextp <= p) return 0
            p = nextp
        }
    }
    return (is_http && (has_octo || allow_legacy)) ? 1 : 0
}
function check_group(grp,   n, p, c, kstart, key, bash_ok, legacy_matcher, hooks_arr, mval, hn, hp, hobj, hcount, i, hlist) {
    n = length(grp)
    bash_ok = 1
    legacy_matcher = 0
    hooks_arr = ""
    p = 2
    while (p <= n) {
        p = skip_ws(grp, p, n)
        c = substr(grp, p, 1)
        if (c == "}") break
        if (c == ",") { p++; continue }
        if (c != "\"") return 0
        kstart = p + 1
        p = skip_str(grp, p, n)
        key = substr(grp, kstart, p - 1 - kstart)
        p = skip_ws(grp, p, n)
        if (substr(grp, p, 1) != ":") return 0
        p = skip_ws(grp, p + 1, n)
        c = substr(grp, p, 1)
        if (c == "\"") {
            mval = substr(grp, p + 1, skip_str(grp, p, n) - 1 - (p + 1))
            p = skip_str(grp, p, n)
            if (key == "matcher") {
                bash_ok = (mval == "" || mval == "*" || mval == ".*" || mval ~ /(^|\|)Bash(\||$)/) ? 1 : 0
            }
        } else if (c == "{") {
            mval = extract_balanced(grp, p, n, "{", "}")
            if (mval == "") return 0
            p += length(mval)
            if (key == "matcher") {
                bash_ok = (mval ~ /"tool"[ \t\r\n]*:[ \t\r\n]*"Bash"/) ? 1 : 0
                if (bash_ok && index(mval, "\"orchestrate\\\\.sh.*(probe|grasp|tangle|ink|embrace)\"") > 0) {
                    legacy_matcher = 1
                }
            }
        } else if (c == "[") {
            mval = extract_balanced(grp, p, n, "[", "]")
            if (mval == "") return 0
            p += length(mval)
            if (key == "hooks") hooks_arr = mval
        } else {
            mval = ""
            while (p <= n) {
                c = substr(grp, p, 1)
                if (c == "," || c == "}" || c == " " || c == "\t" || c == "\r" || c == "\n") break
                mval = mval c
                p++
            }
            if (mval == "") return 0
            if (key == "matcher") {
                bash_ok = (mval == "null") ? 1 : 0
            }
        }
    }
    if (!bash_ok || hooks_arr == "") return 0
    hn = length(hooks_arr)
    hp = 2
    hcount = 0
    while (hp <= hn) {
        hp = skip_ws(hooks_arr, hp, hn)
        c = substr(hooks_arr, hp, 1)
        if (c == "]") break
        if (c == ",") { hp++; continue }
        if (c == "{") {
            hobj = extract_balanced(hooks_arr, hp, hn, "{", "}")
            if (hobj == "") return 0
            hp += length(hobj)
            hcount++
            hlist[hcount] = hobj
        } else {
            mval = skip_value(hooks_arr, hp, hn)
            if (mval <= hp) return 0
            hp = mval
            hcount++
            hlist[hcount] = ""
        }
    }
    for (i = 1; i <= hcount; i++) {
        if (hlist[i] != "" && check_hook(hlist[i], (legacy_matcher && hcount == 1) ? 1 : 0)) {
            return 1
        }
    }
    return 0
}
{ buf = buf $0 "\n" }
END {
    n = length(buf)
    p = 1
    found_arr = ""
    while (p <= n) {
        c = substr(buf, p, 1)
        if (c == "\"") {
            kstart = p + 1
            p = skip_str(buf, p, n)
            key = substr(buf, kstart, p - 1 - kstart)
            if (key == "PostToolUse") {
                q = skip_ws(buf, p, n)
                if (substr(buf, q, 1) == ":") {
                    q = skip_ws(buf, q + 1, n)
                    if (substr(buf, q, 1) == "[") {
                        found_arr = extract_balanced(buf, q, n, "[", "]")
                        break
                    }
                }
            }
            continue
        }
        p++
    }
    if (found_arr == "") exit 1
    an = length(found_arr)
    ap = 2
    while (ap <= an) {
        ap = skip_ws(found_arr, ap, an)
        c = substr(found_arr, ap, 1)
        if (c == "]") break
        if (c == ",") { ap++; continue }
        if (c == "{") {
            grp = extract_balanced(found_arr, ap, an, "{", "}")
            if (grp == "") break
            ap += length(grp)
            if (check_group(grp)) exit 0
        } else if (c == "\"") {
            ap = skip_str(found_arr, ap, an)
        } else {
            ap++
        }
    }
    exit 1
}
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
# behavior outside a workflow. Full also enables output compression unless the
# user explicitly disabled it.
if [[ "$PROFILE_POST_TOOL" == true ]] && declare -F octo_hook_workflow_active >/dev/null 2>&1 && octo_hook_workflow_active "$STDIN_DATA"; then
    OCTOPUS_CONTEXT_AWARENESS="${OCTOPUS_CONTEXT_AWARENESS:-on}"
    OCTO_STRATEGY_ROTATION="${OCTO_STRATEGY_ROTATION:-on}"
    if [[ "$PROFILE_NAME" == full ]]; then
        OCTOPUS_COMPRESS_ENABLED="${OCTOPUS_COMPRESS_ENABLED:-true}"
    fi
fi

# A statusline bridge by itself is display state, not consent to model-context
# injection.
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

# 4c. Output compressor — only on large outputs (>3K chars)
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
