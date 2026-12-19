#!/usr/bin/env bash
# Native Windows has no supported Octopus runtime.
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) exit 0 ;;
esac
# Claude Octopus — UserPromptSubmit Hook (v9.11.0)
# Explicit /octo:* commands always get alias/title handling. Plain-language
# classification and routing are opt-in.
#
# v9.11.0: Opt-in auto-invoke mode — strong signals fire immediately,
# weak signals fire on repeat intent in the same session.
# Controlled by OCTOPUS_AUTO_ROUTER_MODE=off|suggest|invoke.
# Legacy OCTOPUS_AUTO_INVOKE remains supported.
#
# v9.6.0: Confidence levels (HIGH/LOW), provider pre-warming,
# persona context injection on HIGH confidence.
#
# Hook event: UserPromptSubmit
# ═══════════════════════════════════════════════════════════════════════════════

set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur. EXIT (not
# ERR) avoids over-firing on intermediate `grep -o`/`cmd | ...` inside $() that
# the hook's logic already handles. See issue #313.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT

# Provider subprocesses run through Octopus and must not re-enter the
# user-facing auto-router. Without this boundary a Claude/Codex child can
# recursively launch another embrace workflow.
[[ "${OCTOPUS_PROVIDER_CHILD:-false}" == "true" ]] && exit 0

escape_for_json() {
    local s="$1"
    if [[ ${#s} -gt 2048 ]]; then
        if command -v python3 &>/dev/null; then
            printf '%s' "$s" | python3 -c 'import json, sys; sys.stdout.write(json.dumps(sys.stdin.read(), ensure_ascii=False)[1:-1])'
            return $?
        elif command -v jq &>/dev/null; then
            printf '%s' "$s" | jq -Rsj 'tojson[1:-1]' 2>/dev/null || printf '%s' "$s" | jq -Rsr 'tojson[1:-1]' | tr -d '\n'
            return $?
        fi
    fi
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '%s' "$s"
}

emit_user_prompt_context() {
    local context="$1"
    local escaped
    escaped=$(escape_for_json "$context")
    printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","additionalContext":"%s"}}\n' "$escaped"
}

emit_user_prompt_title() {
    local title="$1"
    local escaped
    escaped=$(escape_for_json "$title")
    printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","sessionTitle":"%s"}}\n' "$escaped"
}

emit_user_prompt_title_and_context() {
    local title="$1"
    local context="$2"
    local escaped_title escaped_context
    escaped_title=$(escape_for_json "$title")
    escaped_context=$(escape_for_json "$context")
    printf '{"hookSpecificOutput":{"hookEventName":"UserPromptSubmit","sessionTitle":"%s","additionalContext":"%s"}}\n' "$escaped_title" "$escaped_context"
}

normalize_router_mode() {
    local raw
    raw=$(printf '%s' "${1:-}" | tr '[:upper:]' '[:lower:]' | tr '_' '-')
    case "$raw" in
        off|disabled|disable|none|0) echo "off" ;;
        suggest|suggestion|advisory|hint|hints|false|no) echo "suggest" ;;
        invoke|auto|auto-invoke|autoinvoke|mandatory|true|yes|on|1) echo "invoke" ;;
        *) return 1 ;;
    esac
}

json_pref_value() {
    local file="$1"
    local key="$2"
    [[ -f "$file" ]] || return 1
    command -v python3 &>/dev/null || return 1
    python3 -c "
import json, sys
try:
    with open(sys.argv[1]) as f:
        data = json.load(f)
    value = data.get(sys.argv[2], None)
    if value is not None:
        print(str(value))
except Exception:
    pass
" "$file" "$key" 2>/dev/null
}

# Read hook input from stdin
if [ -t 0 ]; then exit 0; fi
if command -v timeout &>/dev/null; then
    INPUT=$(timeout 3 cat 2>/dev/null || true)
else
    INPUT=$(cat 2>/dev/null || true)
fi
[[ -z "$INPUT" ]] && exit 0

# Fast path for the default-off mode. Avoid starting Python/jq/grep on ordinary
# prompts; only explicit /octo:* input needs parsing when no opt-in is present.
_router_override="${OCTOPUS_AUTO_ROUTER_MODE:-${OCTOPUS_AUTO_INVOKE:-}}"
_router_setting_present=false
for _router_file in \
    "${CLAUDE_PLUGIN_ROOT:-.}/settings.json" \
    "${CLAUDE_PLUGIN_ROOT:-.}/.claude-plugin/settings.json" \
    "${HOME}/.claude-octopus/preferences.json"
do
    if [[ -r "$_router_file" ]]; then
        _router_text=""
        IFS= read -r -d '' _router_text < "$_router_file" || true
        case "$_router_text" in
            *'"OCTOPUS_AUTO_ROUTER_MODE"'*|*'"OCTOPUS_AUTO_INVOKE"'*|*'"auto_router_mode"'*|*'"auto_invoke"'*)
                _router_setting_present=true
                break
                ;;
        esac
    fi
done
if [[ -z "$_router_override" && "$_router_setting_present" == "false" ]]; then
    case "$INPUT" in
        *[Oo][Cc][Tt][Oo]:*) ;;
        *) exit 0 ;;
    esac
fi

# Extract the user's prompt text (python3 preferred, jq fallback)
if command -v python3 &>/dev/null; then
    PROMPT=$(printf '%s' "$INPUT" | python3 -c "
import sys, json
d = json.load(sys.stdin)
print(d.get('prompt', d.get('message', '')))" 2>/dev/null) || true
elif command -v jq &>/dev/null; then
    PROMPT=$(printf '%s' "$INPUT" | jq -r '.prompt // .message // ""' 2>/dev/null) || true
else
    exit 0
fi

[[ -z "$PROMPT" ]] && exit 0

_strip_leading_ws() {
    local _src="$1" _out_var="$2" _chunk="" _ws="" _res=""
    if [[ "$_src" == [[:space:]]* ]]; then
        _chunk="${_src:0:4096}"
        _ws="${_chunk%%[![:space:]]*}"
        if [[ ${#_ws} -lt ${#_chunk} ]]; then
            _src="${_src#"$_ws"}"
        elif command -v python3 &>/dev/null; then
            _res="$(printf '%s' "$_src" | python3 -c 'import sys; sys.stdout.write(sys.stdin.read().lstrip() + "x")')"
            _src="${_res%x}"
        else
            while :; do
                _chunk="${_src:0:4096}"
                [[ -z "$_chunk" ]] && { _src=""; break; }
                _ws="${_chunk%%[![:space:]]*}"
                [[ -z "$_ws" ]] && break
                _src="${_src#"$_ws"}"
            done
        fi
    fi
    printf -v "$_out_var" '%s' "$_src"
}

# ═══════════════════════════════════════════════════════════════════════════════
# GUARD: Never route on system-generated events (issue #632). Task notifications,
# system reminders, and other harness-injected turns are not user intent.
# ═══════════════════════════════════════════════════════════════════════════════
PROMPT_HEAD=""
_strip_leading_ws "$PROMPT" PROMPT_HEAD
case "$PROMPT_HEAD" in
    "[SYSTEM NOTIFICATION"*|"<task-notification>"*|"<system-reminder>"*|"<local-command-stdout>"*)
        exit 0
        ;;
esac

# ═══════════════════════════════════════════════════════════════════════════════
# GUARD: Skip if user already invoked an /octo: command (prevent double-exec)
# ═══════════════════════════════════════════════════════════════════════════════
PROMPT_LOWER=$(printf '%s' "$PROMPT" | tr '[:upper:]' '[:lower:]')
HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd 2>/dev/null || echo ".")"
OCTO_PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-$(cd "$HOOK_DIR/.." && pwd 2>/dev/null || echo ".")}"
OCTO_COMMANDS_DIR="${OCTO_PLUGIN_ROOT}/commands"
OCTO_SKILLS_DIR="${OCTO_PLUGIN_ROOT}/skills"
OCTO_COMPAT_FILE="${OCTO_PLUGIN_ROOT}/config/command-compatibility.json"

_octo_is_safe_token() {
    local token="${1:-}"
    [[ -n "$token" ]] || return 1
    case "$token" in
        *[!abcdefghijklmnopqrstuvwxyz0123456789_-]*|-*|_* ) return 1 ;;
        *) return 0 ;;
    esac
}

octo_command_exists() {
    local cmd="$1"
    _octo_is_safe_token "$cmd" || return 1
    [[ -f "${OCTO_COMMANDS_DIR}/${cmd}.md" ]]
}

octo_skill_path() {
    local target="${1:-}" candidate=""
    _octo_is_safe_token "$target" || return 1
    if [[ -f "${OCTO_SKILLS_DIR}/${target}/SKILL.md" ]]; then
        printf '%s\n' "${OCTO_SKILLS_DIR}/${target}/SKILL.md"
        return 0
    fi
    for candidate in "${OCTO_SKILLS_DIR}"/*/"${target}/SKILL.md"; do
        if [[ -f "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

octo_invocable_names() {
    local path
    for path in "$OCTO_COMMANDS_DIR"/*.md; do
        [[ -f "$path" ]] || continue
        path="${path##*/}"
        printf '%s\n' "${path%.md}"
    done
    for path in "$OCTO_SKILLS_DIR"/*/SKILL.md "$OCTO_SKILLS_DIR"/*/*/SKILL.md; do
        [[ -f "$path" ]] || continue
        path="${path%/SKILL.md}"
        printf '%s\n' "${path##*/}"
    done
}

# Look up an alias from config/command-compatibility.json (data-driven).
# Prints "<kind>|<target>" where kind is "command" or "skill", and returns 0.
octo_resolve_alias() {
    local cmd="$1"
    local result="" kind="" target=""
    [[ -r "$OCTO_COMPAT_FILE" ]] || return 1
    _octo_is_safe_token "$cmd" || return 1
    if command -v python3 &>/dev/null; then
        result=$(python3 -c '
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        data = json.load(f)
    if not isinstance(data, dict):
        raise SystemExit(1)
    aliases = data.get("aliases")
    if not isinstance(aliases, dict) or sys.argv[2] not in aliases:
        raise SystemExit(1)
    entry = aliases[sys.argv[2]]
    if isinstance(entry, str):
        kind, target = "command", entry
    elif isinstance(entry, dict):
        target = entry.get("target", "")
        kind = entry.get("kind", "command")
    else:
        raise SystemExit(1)
    if kind in ("command", "skill") and isinstance(target, str) and target:
        print(f"{kind}|{target}")
    else:
        raise SystemExit(1)
except Exception:
    raise SystemExit(1)
' "$OCTO_COMPAT_FILE" "$cmd" 2>/dev/null) || return 1
    elif command -v jq &>/dev/null; then
        result=$(jq -r --arg cmd "$cmd" '
            if (type == "object") and (.aliases | type == "object") and (.aliases | has($cmd)) then
                .aliases[$cmd] |
                if type == "string" then
                    "command|" + .
                elif type == "object" then
                    (if has("kind") then .kind else "command" end) as $k |
                    if (.target | type == "string") and (.target | length > 0) and ($k == "command" or $k == "skill") then
                        $k + "|" + .target
                    else
                        empty
                    end
                else
                    empty
                end
            else
                empty
            end
        ' "$OCTO_COMPAT_FILE" 2>/dev/null) || return 1
    else
        return 1
    fi
    [[ -n "$result" ]] || return 1
    kind="${result%%|*}"
    target="${result#*|}"
    [[ "$kind" == "command" || "$kind" == "skill" ]] || return 1
    _octo_is_safe_token "$target" || return 1
    printf '%s|%s\n' "$kind" "$target"
}

# Look up deprecation metadata for a registered command from config/command-compatibility.json.
# Prints "<destination>|<removal_version>|<replacement>" and returns 0 when deprecated.
octo_lookup_deprecation() {
    local cmd="$1"
    local result="" dest="" rest="" removal="" replacement="" _compat_raw="" _rest="" _probe="" _maybe_dep=false
    [[ -r "$OCTO_COMPAT_FILE" ]] || return 1
    _octo_is_safe_token "$cmd" || return 1
    # Fast pure-Bash pre-filter avoids spawning python3/jq on non-deprecated commands.
    # Avoids ${var//[[:space:]]/} which is O(N^2) in Bash 3.2 UTF-8 locales on macOS.
    # Falls back to full JSON parsing if the file exceeds 32 KB, uses \u escapes,
    # or has >128 bytes of whitespace between "command", ":", and the value.
    IFS= read -r -d '' _compat_raw < "$OCTO_COMPAT_FILE" || true
    if [[ ${#_compat_raw} -lt 32768 ]]; then
        case "$_compat_raw" in
            *'\u'*) _maybe_dep=true ;;
            *)
                _rest="$_compat_raw"
                while [[ "$_rest" == *'"command"'* ]]; do
                    _rest="${_rest#*\"command\"}"
                    _probe="${_rest:0:128}"
                    while [[ "$_probe" == [[:space:]]* ]]; do _probe="${_probe#?}"; done
                    if [[ -z "$_probe" ]]; then
                        _maybe_dep=true
                        break
                    fi
                    [[ "$_probe" == :* ]] || continue
                    _probe="${_probe#:}"
                    while [[ "$_probe" == [[:space:]]* ]]; do _probe="${_probe#?}"; done
                    if [[ -z "$_probe" || "$_probe" == '"'"$cmd"'"'* || ${#_probe} -lt $(( ${#cmd} + 2 )) ]]; then
                        _maybe_dep=true
                        break
                    fi
                done
                ;;
        esac
    else
        _maybe_dep=true
    fi
    [[ "$_maybe_dep" == true ]] || return 1
    if command -v python3 &>/dev/null; then
        result=$(python3 -c '
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        data = json.load(f)
    if not isinstance(data, dict):
        raise SystemExit(1)
    entries = data.get("entries")
    if not isinstance(entries, list):
        raise SystemExit(1)
    default_removal = data.get("minimum_removal_version")
    for item in entries:
        if isinstance(item, dict) and item.get("command") == sys.argv[2]:
            dest = item.get("destination")
            removal = item["removal_version"] if "removal_version" in item else default_removal
            if isinstance(dest, str) and dest and isinstance(removal, str) and removal:
                repl = item.get("replacement")
                if not (isinstance(repl, str) and repl):
                    args = item.get("arguments")
                    vals = [v for v in args.values() if isinstance(v, str) and v] if isinstance(args, dict) else []
                    repl = f"/octo:{dest}" + ((" " + " ".join(vals)) if vals else "")
                print(f"{dest}|{removal}|{repl}")
                raise SystemExit(0)
    raise SystemExit(1)
except Exception:
    raise SystemExit(1)
' "$OCTO_COMPAT_FILE" "$cmd" 2>/dev/null) || return 1
    elif command -v jq &>/dev/null; then
        result=$(jq -r --arg cmd "$cmd" '
            if (type == "object") and (.entries | type == "array") then
                (.minimum_removal_version) as $min |
                first(
                    .entries[]
                    | select(type == "object" and .command == $cmd)
                    | (if has("removal_version") then .removal_version else $min end) as $rem
                    | select((.destination | type == "string") and (.destination | length > 0)
                             and ($rem | type == "string") and ($rem | length > 0))
                    | (
                        if (.replacement | type == "string") and (.replacement | length > 0) then
                            .replacement
                        else
                            ([(.arguments | if type == "object" then .[] else empty end) | select(type == "string" and length > 0)] | join(" ")) as $argvals |
                            "/octo:" + .destination + (if ($argvals | length) > 0 then " " + $argvals else "" end)
                        end
                      ) as $repl
                    | .destination + "|" + $rem + "|" + $repl
                ) // empty
            else
                empty
            end
        ' "$OCTO_COMPAT_FILE" 2>/dev/null) || return 1
    else
        return 1
    fi
    [[ -n "$result" ]] || return 1
    dest="${result%%|*}"
    rest="${result#*|}"
    removal="${rest%%|*}"
    replacement="${rest#*|}"
    _octo_is_safe_token "$dest" || return 1
    case "$removal" in
        ""|*[!0123456789.]* ) return 1 ;;
    esac
    case "$replacement" in
        "/octo:${dest}"|"/octo:${dest} "*) ;;
        *) replacement="/octo:${dest}" ;;
    esac
    case "$replacement" in
        *[!abcdefghijklmnopqrstuvwxyz0123456789_:/\ -]* ) replacement="/octo:${dest}" ;;
    esac
    printf '%s|%s|%s\n' "$dest" "$removal" "$replacement"
}

# Look up removed-in-v12 migration metadata from config/command-compatibility.json.
# Prints "<destination>|<removed_in>|<replacement>" and returns 0 when retired.
octo_lookup_removed() {
    local cmd="$1"
    local result="" dest="" rest="" removed_in="" replacement=""
    [[ -r "$OCTO_COMPAT_FILE" ]] || return 1
    _octo_is_safe_token "$cmd" || return 1
    if command -v python3 &>/dev/null; then
        result=$(python3 -c '
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        data = json.load(f)
    if not isinstance(data, dict):
        raise SystemExit(1)
    removed = data.get("removed_in_v12")
    if not isinstance(removed, dict) or sys.argv[2] not in removed:
        raise SystemExit(1)
    item = removed[sys.argv[2]]
    if not isinstance(item, dict):
        raise SystemExit(1)
    dest = item.get("destination")
    ver = item.get("removed_in")
    if not (isinstance(ver, str) and ver):
        ver = "12.0.0"
    if isinstance(dest, str) and dest:
        repl = item.get("replacement")
        if not (isinstance(repl, str) and repl):
            args = item.get("arguments")
            vals = [v for v in args.values() if isinstance(v, str) and v] if isinstance(args, dict) else []
            repl = f"/octo:{dest}" + ((" " + " ".join(vals)) if vals else "")
        print(f"{dest}|{ver}|{repl}")
        raise SystemExit(0)
    raise SystemExit(1)
except Exception:
    raise SystemExit(1)
' "$OCTO_COMPAT_FILE" "$cmd" 2>/dev/null) || return 1
    elif command -v jq &>/dev/null; then
        result=$(jq -r --arg cmd "$cmd" '
            if (type == "object") and (.removed_in_v12 | type == "object") and (.removed_in_v12 | has($cmd)) then
                .removed_in_v12[$cmd]
                | select(type == "object")
                | (if (.removed_in | type == "string") and (.removed_in | length > 0) then .removed_in else "12.0.0" end) as $ver
                | select((.destination | type == "string") and (.destination | length > 0))
                | (
                    if (.replacement | type == "string") and (.replacement | length > 0) then
                        .replacement
                    else
                        ([(.arguments | if type == "object" then .[] else empty end) | select(type == "string" and length > 0)] | join(" ")) as $argvals |
                        "/octo:" + .destination + (if ($argvals | length) > 0 then " " + $argvals else "" end)
                    end
                  ) as $repl
                | .destination + "|" + $ver + "|" + $repl
            else
                empty
            end
        ' "$OCTO_COMPAT_FILE" 2>/dev/null) || return 1
    else
        return 1
    fi
    [[ -n "$result" ]] || return 1
    dest="${result%%|*}"
    rest="${result#*|}"
    removed_in="${rest%%|*}"
    replacement="${rest#*|}"
    _octo_is_safe_token "$dest" || return 1
    case "$removed_in" in
        ""|*[!0123456789.]* ) return 1 ;;
    esac
    case "$replacement" in
        "/octo:${dest}"|"/octo:${dest} "*) ;;
        *) replacement="/octo:${dest}" ;;
    esac
    case "$replacement" in
        *[!abcdefghijklmnopqrstuvwxyz0123456789_:/\ -]* ) replacement="/octo:${dest}" ;;
    esac
    printf '%s|%s|%s\n' "$dest" "$removed_in" "$replacement"
}

octo_log_alias_event() {
    local kind="$1"
    local raw="$2"
    local target="${3:-}"
    mkdir -p "${HOME}/.claude-octopus" 2>/dev/null || return 0
    printf '%s\t%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$kind" "$raw" "$target" >> "${HOME}/.claude-octopus/alias-log.tsv" 2>/dev/null || true
}

octo_fuzzy_suggestions() {
    local raw="$1"
    local names="$2"
    [[ -n "$names" ]] || return 1
    if command -v python3 &>/dev/null; then
        python3 - "$raw" "$names" <<'PY' 2>/dev/null
import difflib
import sys

raw = sys.argv[1]
commands = sorted(set(sys.argv[2].split()))
matches = difflib.get_close_matches(raw, commands, n=3, cutoff=0.58)
if not matches:
    matches = [c for c in commands if c.startswith(raw[:3])][:3]
print(" ".join(matches))
PY
        return 0
    fi

    local candidate emitted=0
    while IFS= read -r candidate; do
        if [[ "$candidate" == "$raw"* || "$candidate" == "${raw:0:3}"* ]]; then
            printf '%s ' "$candidate"
            emitted=$((emitted + 1))
            [[ $emitted -ge 3 ]] && break
        fi
    done <<< "$names"
    [[ $emitted -gt 0 ]]
}

# ── Session title auto-naming (CC v2.1.94+, SUPPORTS_SESSION_TITLE_HOOK) ──
# When user invokes /octo: command, auto-title the session for easier /resume.
# Only sets title if no prior /rename (session_title absent or auto-generated).
# Respects OCTOPUS_AUTO_TITLE=false to disable.
# ── Session title auto-naming (CC v2.1.94+, SUPPORTS_SESSION_TITLE_HOOK) ──
# When user invokes /octo: command, auto-title the session for easier /resume.
# Only sets title on first /octo: invocation per session. Respects /rename.
_OCTO_EXPLICIT=false
if [[ "$PROMPT_LOWER" == /octo:* ]] || [[ "$PROMPT_LOWER" == "octo:"* ]]; then
    _OCTO_EXPLICIT=true
    _HEAD_128="${PROMPT:0:128}"
    _FIRST_LINE="${_HEAD_128%%$'\n'*}"
    _RAW_CMD=$(printf '%s\n' "$_FIRST_LINE" | sed -E -n '1s|^/?[Oo][Cc][Tt][Oo]:([A-Za-z0-9_-]+).*|\1|p')
    _CMD=$(printf '%s' "$_RAW_CMD" | tr '[:upper:]' '[:lower:]')
    if [[ -n "$_RAW_CMD" ]]; then
        _ARGS="${PROMPT#*:}"
        _ARGS="${_ARGS#"$_RAW_CMD"}"
        _strip_leading_ws "$_ARGS" _ARGS
    else
        _ARGS=""
    fi

    _KNOWN_CMDS=$(octo_invocable_names)
    if [[ -n "$_CMD" && -n "$_KNOWN_CMDS" ]] && ! grep -qxF -- "$_CMD" <<< "$_KNOWN_CMDS"; then
        if _ALIAS_ENTRY=$(octo_resolve_alias "$_CMD"); then
            _ALIAS_KIND="${_ALIAS_ENTRY%%|*}"
            _ALIAS_TARGET="${_ALIAS_ENTRY#*|}"
            _ALIAS_PATH=""
            if [[ "$_ALIAS_KIND" == "command" ]] && octo_command_exists "$_ALIAS_TARGET"; then
                _ALIAS_PATH="${OCTO_COMMANDS_DIR}/${_ALIAS_TARGET}.md"
            elif [[ "$_ALIAS_KIND" == "skill" ]] && _ALIAS_PATH=$(octo_skill_path "$_ALIAS_TARGET"); then
                :
            fi
            if [[ -n "$_ALIAS_PATH" ]]; then
                octo_log_alias_event "alias" "$_RAW_CMD" "$_ALIAS_TARGET"
                emit_user_prompt_context "[🐙 Octopus] Alias resolved: /octo:${_RAW_CMD} -> /octo:${_ALIAS_TARGET}. Treat this explicit invocation as /octo:${_ALIAS_TARGET}; load and follow ${_ALIAS_PATH} with arguments \"$(escape_for_json "$_ARGS")\" before responding."
                exit 0
            fi
        fi
        if _REMOVED_ENTRY=$(octo_lookup_removed "$_CMD"); then
            _REM_DEST="${_REMOVED_ENTRY%%|*}"
            _REM_REST="${_REMOVED_ENTRY#*|}"
            _REM_VER="${_REM_REST%%|*}"
            _REM_REPLACEMENT="${_REM_REST#*|}"
            if octo_command_exists "$_REM_DEST"; then
                octo_log_alias_event "removed" "$_RAW_CMD" "$_REM_DEST"
                emit_user_prompt_context "[🐙 Octopus] Migration notice: /octo:${_CMD} was removed in v${_REM_VER} — use ${_REM_REPLACEMENT} instead."
                exit 0
            fi
        fi
        _SUGGESTIONS=$(octo_fuzzy_suggestions "$_CMD" "$_KNOWN_CMDS" || true)
        if [[ -n "$_SUGGESTIONS" ]]; then
            octo_log_alias_event "fuzzy" "$_RAW_CMD" "$_SUGGESTIONS"
            _FORMATTED=$(printf '%s' "$_SUGGESTIONS" | awk '{for (i=1; i<=NF; i++) printf "%s/octo:%s", (i>1?", ":""), $i}')
            emit_user_prompt_context "[🐙 Octopus] Unknown command /octo:${_RAW_CMD}. Did you mean ${_FORMATTED}? Do not guess; ask the user to choose one unless the intended command is obvious from the prompt."
            exit 0
        fi
        emit_user_prompt_context "[🐙 Octopus] Unknown command /octo:${_RAW_CMD}. Do not guess; ask the user which command they meant."
        exit 0
    fi

    _DEP_NOTICE=""
    if [[ -n "$_CMD" ]] && _DEP_ENTRY=$(octo_lookup_deprecation "$_CMD"); then
        _DEP_DEST="${_DEP_ENTRY%%|*}"
        _DEP_REST="${_DEP_ENTRY#*|}"
        _DEP_REMOVAL="${_DEP_REST%%|*}"
        _DEP_REPLACEMENT="${_DEP_REST#*|}"
        if octo_command_exists "$_DEP_DEST"; then
            _DEP_NOTICE="[🐙 Octopus] Deprecation notice: /octo:${_CMD} is deprecated in favor of ${_DEP_REPLACEMENT} (scheduled for removal in v${_DEP_REMOVAL}). Continuing with /octo:${_CMD} during the compatibility window."
        fi
    fi

    if [[ "$_RAW_CMD" != "$_CMD" ]]; then
        octo_log_alias_event "case" "$_RAW_CMD" "$_CMD"
        _CANON_MSG="[🐙 Octopus] Command canonicalized: /octo:${_RAW_CMD} -> /octo:${_CMD}. Treat this invocation as /octo:${_CMD}."
        if [[ -n "$_DEP_NOTICE" ]]; then
            _CANON_MSG="${_CANON_MSG} ${_DEP_NOTICE}"
        fi
        emit_user_prompt_context "$_CANON_MSG"
        exit 0
    fi

    if [[ "${OCTOPUS_AUTO_TITLE:-true}" != "false" ]]; then
        if [[ -n "$_CMD" ]]; then
            _SESSION_ID=$(printf '%s' "$INPUT" | grep -o '"session_id":"[^"]*"' | head -1 | cut -d'"' -f4)
            _TITLE_FILE="${HOME}/.claude-octopus/.session-titled-${_SESSION_ID:-unknown}"
            if [[ ! -f "$_TITLE_FILE" ]]; then
                touch "$_TITLE_FILE" 2>/dev/null || true
                if [[ -n "$_DEP_NOTICE" ]]; then
                    emit_user_prompt_title_and_context "Octopus: /octo:${_CMD}" "$_DEP_NOTICE"
                else
                    emit_user_prompt_title "Octopus: /octo:${_CMD}"
                fi
                exit 0
            fi
        fi
    fi

    if [[ -n "$_DEP_NOTICE" ]]; then
        emit_user_prompt_context "$_DEP_NOTICE"
        exit 0
    fi
    # Don't exit — fall through for intent tracking, but suppress auto-invoke below
fi
# Skip command-message XML tags (skill invocations already in progress)
if [[ "$PROMPT" == *"<command-message>octo:"* ]] || [[ "$PROMPT" == *"<command-name>/octo:"* ]]; then
    exit 0
fi

# ═══════════════════════════════════════════════════════════════════════════════
# SETTINGS: Load auto-router preference
# Precedence (highest wins): Env var > preferences.json > settings.json > default
# ═══════════════════════════════════════════════════════════════════════════════
AUTO_ROUTER_MODE="off"

# Tier 1: settings.json (plugin default). Prefer the current plugin-root
# settings.json path, but keep the old .claude-plugin/settings.json fallback.
SETTINGS_FILE="${CLAUDE_PLUGIN_ROOT:-.}/settings.json"
[[ -f "$SETTINGS_FILE" ]] || SETTINGS_FILE="${CLAUDE_PLUGIN_ROOT:-.}/.claude-plugin/settings.json"
if [[ -f "$SETTINGS_FILE" ]]; then
    _setting_router=$(json_pref_value "$SETTINGS_FILE" "OCTOPUS_AUTO_ROUTER_MODE" || true)
    _setting_legacy=$(json_pref_value "$SETTINGS_FILE" "OCTOPUS_AUTO_INVOKE" || true)
    if [[ -n "$_setting_router" ]] && _mode=$(normalize_router_mode "$_setting_router"); then
        AUTO_ROUTER_MODE="$_mode"
    elif [[ -n "$_setting_legacy" ]] && _mode=$(normalize_router_mode "$_setting_legacy"); then
        AUTO_ROUTER_MODE="$_mode"
    fi
fi

# Tier 2: preferences.json (user preference, survives sessions)
PREFS_FILE="${HOME}/.claude-octopus/preferences.json"
if [[ -f "$PREFS_FILE" ]]; then
    _pref_router=$(json_pref_value "$PREFS_FILE" "auto_router_mode" || true)
    _pref_legacy=$(json_pref_value "$PREFS_FILE" "auto_invoke" || true)
    if [[ -n "$_pref_router" ]] && _mode=$(normalize_router_mode "$_pref_router"); then
        AUTO_ROUTER_MODE="$_mode"
    elif [[ -n "$_pref_legacy" ]] && _mode=$(normalize_router_mode "$_pref_legacy"); then
        AUTO_ROUTER_MODE="$_mode"
    fi
fi

# Tier 3: Env var (highest priority — runtime override for CI/automation)
if [[ -n "${OCTOPUS_AUTO_ROUTER_MODE:-}" ]] && _mode=$(normalize_router_mode "$OCTOPUS_AUTO_ROUTER_MODE"); then
    AUTO_ROUTER_MODE="$_mode"
elif [[ -n "${OCTOPUS_AUTO_INVOKE:-}" ]] && _mode=$(normalize_router_mode "$OCTOPUS_AUTO_INVOKE"); then
    AUTO_ROUTER_MODE="$_mode"
fi

[[ "$AUTO_ROUTER_MODE" == "off" ]] && exit 0

# ═══════════════════════════════════════════════════════════════════════════════
# INTENT CLASSIFICATION — keyword matching (must be fast, <100ms)
# ═══════════════════════════════════════════════════════════════════════════════
INTENT=""
CONFIDENCE="LOW"
KEYWORD_HITS=0
SIGNAL_STRENGTH="weak"  # weak or strong — strong signals auto-invoke on first match

# Ordered to match /octo:auto: specific/specialized workflows first, broad
# build and quick paths last. Compound phrases are strong; broad single words
# stay weak so the hook nudges instead of over-taking the prompt.
set_intent() {
    INTENT="$1"
    KEYWORD_HITS="$2"
    SIGNAL_STRENGTH="$3"
}

if [[ -z "$INTENT" ]]; then
    case "$PROMPT_LOWER" in
        *"end-to-end"*|*"complete lifecycle"*|*"full workflow"*|*"entire project"*|*"whole system"*)
            set_intent "embrace" 2 "strong" ;;
        *"multi-llm"*|*"multi-provider"*|*"all providers"*|*"force multi"*|*"cross-model"*)
            set_intent "multi" 2 "strong" ;;
        *"team of teams"*|*"decompose"*|*"work packages"*|*"split into"*|*"parallel"*)
            set_intent "parallel" 2 "strong" ;;
        *"nlspec"*|*"requirements doc"*|*"define scope"*|*"write spec"*|*"specification"*)
            set_intent "spec" 2 "strong" ;;
        *"security audit"*|*"owasp"*|*"vulnerability scan"*|*"threat model"*|*"cve"*|*"attack surface"*|*"pentest"*)
            set_intent "security" 2 "strong" ;;
        *"security"*|*"vulnerability"*)
            set_intent "security" 1 "weak" ;;
        *"test-driven"*|*"test first"*|*"tdd"*|*"test coverage"*|*"write tests"*|*"unit test"*|*"test suite"*)
            set_intent "tdd" 2 "strong" ;;
        *"debug"*|*"fix bug"*|*"fix this bug"*|*"troubleshoot"*|*"stack trace"*|*"traceback"*|*"error trace"*|*"stacktrace"*|*"failing"*|*"crash"*)
            set_intent "debug" 2 "strong" ;;
        *"not working"*|*"broken"*|*"error"*)
            set_intent "debug" 1 "weak" ;;
        *"ui design"*|*"ux design"*|*"wireframe"*|*"mockup"*|*"design system"*|*"layout"*|*"prototype"*)
            set_intent "design-ui-ux" 2 "strong" ;;
        *"prd"*|*"product requirements"*|*"product spec"*|*"feature requirements"*)
            set_intent "prd" 2 "strong" ;;
        *"brainstorm"*|*"ideate"*|*"ideas"*|*"thought experiment"*|*"what if"*)
            set_intent "brainstorm" 2 "strong" ;;
        *"presentation"*|*"slides"*|*"slide deck"*|*"pitch deck"*|*"deck"*)
            set_intent "deck" 2 "strong" ;;
        *"documentation"*|*"api docs"*|*"write docs"*|*"readme"*|*"docstring"*)
            set_intent "docs" 2 "strong" ;;
    esac
fi

if [[ -z "$INTENT" ]]; then
    case "$PROMPT_LOWER" in
        *"research options"*|*"research "*|*"investigate "*|*"explore "*|*"study "*|*"understand patterns"*|*"analyze ecosystem"*)
            set_intent "discover" 2 "strong" ;;
        *"code review"*|*"pr review"*|*"review code"*|*"review this pr"*|*"review my changes"*|*"check quality"*|*"audit code"*)
            set_intent "review" 2 "strong" ;;
        *"validate"*|*"inspect"*|*"verify"*|*"review"*)
            set_intent "review" 1 "weak" ;;
        *"should we "*|*" vs "*|*" versus "*|*"decide between"*|*"which is better"*|*"trade-off"*|*"tradeoff"*|*"compare alternatives"*|*"compare "*)
            set_intent "debate" 2 "strong" ;;
    esac
fi

if [[ -z "$INTENT" ]]; then
    # Promotion safeguards for prompts that lack explicit router keywords but
    # still clearly need multi-model breadth.
    if [[ "$PROMPT_LOWER" == *" or "* ]] || [[ "$PROMPT_LOWER" == *" vs "* ]]; then
        _proper_count=$(printf '%s' "$PROMPT" | python3 -c 'import re,sys; s=sys.stdin.read(); print(len(re.findall(r"`[^`]+`|\b[A-Z][A-Za-z0-9_.-]{2,}\b", s)))' 2>/dev/null || echo 0)
        if [[ "${_proper_count:-0}" -ge 2 ]]; then
            set_intent "debate" 2 "strong"
        fi
    fi
fi

if [[ -z "$INTENT" && "$PROMPT" == *"?" && ${#PROMPT} -ge 40 ]]; then
    case "$PROMPT_LOWER" in
        what\ *|how\ *|why\ *|which\ *|where\ *|when\ *)
            set_intent "discover" 2 "weak" ;;
    esac
fi

if [[ -z "$INTENT" ]]; then
    case "$PROMPT_LOWER" in
        *"implement the following plan"*|*"implement this plan"*|*"execute the plan"*)
            set_intent "develop" 3 "strong" ;;
        *"build "*|*"create "*|*"implement "*|*"develop "*|*"refactor"*|*"simplify"*|*"clean up"*|*"performance"*|*"optimize"*|*"slow"*|*"latency"*)
            set_intent "develop" 1 "weak" ;;
        *"make "*)
            set_intent "plan" 1 "weak" ;;
        *"quick"*|*"just do it"*|*"simple"*|*"fast"*|*"straightforward"*)
            set_intent "quick" 1 "weak" ;;
    esac
fi

# Determine confidence level
[[ $KEYWORD_HITS -ge 2 ]] && CONFIDENCE="HIGH"

# ═══════════════════════════════════════════════════════════════════════════════
# SESSION TRACKING — detect repeat intent for weak-signal auto-invoke
# ═══════════════════════════════════════════════════════════════════════════════
SESSION_FILE="${HOME}/.claude-octopus/session.json"
REPEAT_INTENT=false

if [[ -n "$INTENT" && -f "$SESSION_FILE" ]] && command -v jq &>/dev/null; then
    # Check if same intent was detected previously in this session
    PREV_INTENT=$(jq -r '.detected_intent // ""' "$SESSION_FILE" 2>/dev/null) || true
    [[ "$PREV_INTENT" == "$INTENT" ]] && REPEAT_INTENT=true

    # Provider pre-warming
    PRIMED="[]"
    _codex=false; _agy=false; _opencode=false
    command -v codex &>/dev/null && [[ -n "${OPENAI_API_KEY:-}" || -f "${HOME}/.codex/auth.json" ]] && _codex=true
    command -v agy &>/dev/null && _agy=true
    command -v opencode &>/dev/null && _opencode=true
    PRIMED=$(python3 -c "
import json
p = ['claude']
if $_codex: p.insert(0, 'codex')
if $_agy: p.insert(1 if $_codex else 0, 'agy')
if $_opencode: p.append('opencode')
print(json.dumps(p))
" 2>/dev/null) || PRIMED='["claude"]'

    # Update session state
    TMP=""
    if TMP=$(mktemp "${SESSION_FILE}.tmp.XXXXXX"); then
        jq --arg intent "$INTENT" --arg conf "$CONFIDENCE" --argjson providers "$PRIMED" \
            '.detected_intent = $intent | .intent_confidence = $conf | .primed_providers = $providers' \
            "$SESSION_FILE" > "$TMP" 2>/dev/null && \
            mv "$TMP" "$SESSION_FILE" 2>/dev/null || rm -f "$TMP"
    fi
fi

# ═══════════════════════════════════════════════════════════════════════════════
# AUTO-INVOKE DECISION
# ═══════════════════════════════════════════════════════════════════════════════
# Map intent to /octo: skill name
SKILL_NAME=""
case "$INTENT" in
    embrace)        SKILL_NAME="octo:embrace" ;;
    multi)          SKILL_NAME="octo:multi" ;;
    parallel)       SKILL_NAME="octo:parallel" ;;
    spec)           SKILL_NAME="octo:spec" ;;
    security)       SKILL_NAME="octo:security" ;;
    review)         SKILL_NAME="octo:review" ;;
    debate)         SKILL_NAME="octo:debate" ;;
    debug)          SKILL_NAME="octo:debug" ;;
    tdd)            SKILL_NAME="octo:tdd" ;;
    develop)        SKILL_NAME="octo:develop" ;;
    discover)       SKILL_NAME="octo:discover" ;;
    design-ui-ux)   SKILL_NAME="octo:design-ui-ux" ;;
    prd)            SKILL_NAME="octo:prd" ;;
    brainstorm)     SKILL_NAME="octo:brainstorm" ;;
    deck)           SKILL_NAME="octo:deck" ;;
    docs)           SKILL_NAME="octo:docs" ;;
    plan)           SKILL_NAME="octo:plan" ;;
    quick)          SKILL_NAME="octo:quick" ;;
esac

# Determine if we should auto-invoke
# Never auto-invoke when user already typed an explicit /octo: command
SHOULD_AUTO_INVOKE=false
if [[ "$_OCTO_EXPLICIT" == "true" ]]; then
    SHOULD_AUTO_INVOKE=false
elif [[ "$AUTO_ROUTER_MODE" == "invoke" && -n "$SKILL_NAME" ]]; then
    if [[ "$SIGNAL_STRENGTH" == "strong" && "$CONFIDENCE" == "HIGH" ]]; then
        # Strong signal + HIGH confidence = auto-invoke on first match
        SHOULD_AUTO_INVOKE=true
    elif [[ "$REPEAT_INTENT" == "true" && "$CONFIDENCE" == "HIGH" ]]; then
        # Repeat intent + HIGH confidence = auto-invoke (user is stuck)
        SHOULD_AUTO_INVOKE=true
    fi
fi

# ═══════════════════════════════════════════════════════════════════════════════
# OUTPUT — inject context or auto-invoke instruction
# ═══════════════════════════════════════════════════════════════════════════════
if [[ -n "$INTENT" ]]; then
    if [[ "$SHOULD_AUTO_INVOKE" == "true" ]]; then
        # Auto-invoke: inject advisory skill routing instruction (issue #632:
        # advisory, never coercive — the agent may decline a mis-route).
        # Escape the prompt once for the Skill args string inside JSON output.
        ESCAPED_ARGS=$(escape_for_json "$PROMPT")

        _ROUTED_COMMAND="${SKILL_NAME#octo:}"
        CONTEXT_MSG="[🐙 Octopus] Opt-in auto-route: ${INTENT} (${CONFIDENCE}, ${SIGNAL_STRENGTH}). If that matches what the user asked for, load and follow ${OCTO_COMMANDS_DIR}/${_ROUTED_COMMAND}.md with arguments \"${ESCAPED_ARGS}\". If this routing does not fit the request, ignore it and answer normally."
    else
        # Standard behavior: inject persona context only
        CONTEXT_MSG="[🐙 Octopus] Detected intent: ${INTENT} (${CONFIDENCE} confidence)."
        if [[ "$CONFIDENCE" == "HIGH" ]]; then
            PERSONA_HINT=""
            case "$INTENT" in
                security)    PERSONA_HINT="Security auditor persona activated — OWASP Top 10, threat modeling, DevSecOps focus." ;;
                review)      PERSONA_HINT="Code reviewer persona activated — quality analysis, vulnerability detection, production reliability." ;;
                debug)       PERSONA_HINT="Debugger persona activated — systematic root cause analysis, hypothesis-driven investigation." ;;
                tdd)         PERSONA_HINT="TDD orchestrator persona activated — red-green-refactor discipline, coverage analysis." ;;
            esac
            [[ -n "$PERSONA_HINT" ]] && CONTEXT_MSG="${CONTEXT_MSG} ${PERSONA_HINT}"

            # Soft nudge for HIGH confidence that didn't auto-invoke
            if [[ "$AUTO_ROUTER_MODE" != "off" && -n "$SKILL_NAME" ]]; then
                CONTEXT_MSG="${CONTEXT_MSG} Tip: /${SKILL_NAME} available for multi-AI analysis."
            fi
        fi
    fi

    emit_user_prompt_context "$CONTEXT_MSG"
    exit 0
fi

exit 0
