#!/bin/bash
# Native Windows has no supported Octopus runtime.
case "${OSTYPE:-}" in
    mingw*|msys*|cygwin*|win32*) exit 0 ;;
esac
# Provider CLI guard — blocks unsafe direct non-interactive provider dispatch.
# PreToolUse hook on Bash. Returns block decision with correction message.
# WHY: `codex "prompt"` launches interactive TUI which fails in non-TTY (Claude Code Bash tool).
#      `codex exec "prompt"` is the correct non-interactive mode.
#      Direct Qwen dispatch can enter OAuth device authorization and open a browser.
#      Direct Gemini dispatch uses a retired individual client. Both bypass Octopus
#      provider admission and authentication checks.
set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur. EXIT (not
# ERR) avoids over-firing on intermediate `grep -o`/`cmd | ...` inside $() that
# the hook's logic already handles. See issue #313.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT


# Note: this gate guards correctness, not user permission policy, so it runs
# regardless of bypassPermissions.

INPUT=$(cat 2>/dev/null || true)
[[ -z "$INPUT" ]] && exit 0

# Fast linear-time JSON extraction + shell segmentation for large payloads (>1 KB)
# to avoid Bash O(N^2) ${source:i:1} indexing on multi-kilobyte commands.
_OCTO_FAST_SEGMENTS=""
_OCTO_USED_FAST_SCANNER=0
_OCTO_FAST_RC=0
if [[ "${#INPUT}" -gt 1024 ]]; then
    if command -v python3 >/dev/null 2>&1; then
        _OCTO_USED_FAST_SCANNER=1
        _OCTO_FAST_SEGMENTS=$(printf '%s' "$INPUT" | python3 -I -c '
import json, sys

sys.setrecursionlimit(max(sys.getrecursionlimit(), 4000))
if hasattr(sys.stdout, "reconfigure"):
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except Exception:
        pass

try:
    raw = sys.stdin.buffer.read()
    if not raw or not raw.strip():
        sys.exit(0)
    data = json.loads(raw.decode("utf-8"))
except BaseException:
    sys.stdout.write("__OCTO_SCAN_FAIL__\n")
    sys.exit(0)

if not isinstance(data, dict):
    sys.exit(0)
ti = data.get("tool_input")
cmd = ti.get("command") if isinstance(ti, dict) else None
if not isinstance(cmd, str) or not cmd:
    sys.exit(0)

SEPS = frozenset(" \t;&|(){}\n")
PLAIN_SEPS = frozenset(";&|(){}\n")
HD_DELIM_SEPS = frozenset(" \t;&|<>()")
TARGETS = ("codex", "qwen", "gemini")

def heredoc_spec(line):
    state = "plain"
    escaped = False
    n = len(line)
    for i in range(n):
        ch = line[i]
        if escaped:
            escaped = False
            continue
        if state == "single":
            if ch == "\x27":
                state = "plain"
        elif state == "double":
            if ch == "\"":
                state = "plain"
            elif ch == "\\":
                escaped = True
        else:
            if ch == "\x27":
                state = "single"
            elif ch == "\"":
                state = "double"
            elif ch == "\\":
                escaped = True
            elif ch == "#":
                if i == 0 or line[i - 1] in (" ", "\t"):
                    return None
            elif ch == "<":
                if i + 1 >= n or line[i + 1] != "<":
                    continue
                j = i + 2
                strip_tabs = False
                if j < n and line[j] == "-":
                    strip_tabs = True
                    j += 1
                while j < n and line[j] in (" ", "\t"):
                    j += 1
                if j >= n:
                    return None
                q = line[j]
                quoted = False
                delim_chars = []
                if q in ("\x27", "\""):
                    quoted = True
                    j += 1
                    while j < n and line[j] != q:
                        delim_chars.append(line[j])
                        j += 1
                    if j >= n:
                        return None
                else:
                    while j < n and line[j] not in HD_DELIM_SEPS:
                        delim_chars.append(line[j])
                        j += 1
                if not delim_chars:
                    return None
                return ("".join(delim_chars), strip_tabs, quoted)
    return None

def strip_quoted_heredocs(src):
    lines = src.split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    out = []
    delimiter = ""
    strip_tabs = False
    quoted = False
    for line in lines:
        if delimiter:
            cand = line.lstrip("\t") if strip_tabs else line
            if cand == delimiter:
                delimiter = ""
                strip_tabs = False
                quoted = False
            out.append("" if quoted else line)
            continue
        out.append(line)
        spec = heredoc_spec(line)
        if spec is not None:
            delimiter, strip_tabs, quoted = spec
    return "\n".join(out)

def command_sub_end(src, start):
    state = "plain"
    escaped = False
    depth = 1
    i = start
    n = len(src)
    while i < n:
        ch = src[i]
        if escaped:
            escaped = False
            i += 1
            continue
        if state == "single":
            if ch == "\x27":
                state = "plain"
        elif state == "double":
            if ch == "\"":
                state = "plain"
            elif ch == "\\":
                escaped = True
            elif ch == "$" and i + 1 < n and src[i + 1] == "(":
                depth += 1
                i += 1
        elif state == "backtick":
            if ch == "`":
                state = "plain"
            elif ch == "\\":
                escaped = True
        else:
            if ch == "\x27":
                state = "single"
            elif ch == "\"":
                state = "double"
            elif ch == "`":
                state = "backtick"
            elif ch == "\\":
                escaped = True
            elif ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
                if depth == 0:
                    return i
        i += 1
    return -1

def backtick_end(src, start):
    escaped = False
    for i in range(start, len(src)):
        ch = src[i]
        if escaped:
            escaped = False
        elif ch == "\\":
            escaped = True
        elif ch == "`":
            return i
    return -1

def emit(seg_chars):
    if not seg_chars:
        return
    seg = "".join(seg_chars)
    for t in TARGETS:
        if t in seg:
            sys.stdout.write(seg + "\n")
            return

def scan(src):
    src = strip_quoted_heredocs(src)
    seg_chars = []
    state = "plain"
    escaped = False
    i = 0
    n = len(src)
    while i < n:
        ch = src[i]
        if escaped:
            if ch == "\n":
                pass
            elif ch in SEPS:
                seg_chars.append("_")
            else:
                seg_chars.append(ch)
            escaped = False
            i += 1
            continue
        if state != "single" and ch == "$" and i + 1 < n and src[i + 1] == "(":
            end = command_sub_end(src, i + 2)
            if end >= 0:
                emit(seg_chars)
                scan(src[i + 2:end])
                seg_chars.append("_")
                i = end + 1
                continue
        if state != "single" and ch == "`":
            end = backtick_end(src, i + 1)
            if end >= 0:
                emit(seg_chars)
                scan(src[i + 1:end])
                seg_chars.append("_")
                i = end + 1
                continue
        if state == "single":
            if ch == "\x27":
                state = "plain"
            elif ch in SEPS:
                seg_chars.append("_")
            else:
                seg_chars.append(ch)
        elif state == "double":
            if ch == "\"":
                state = "plain"
            elif ch == "\\":
                escaped = True
            elif ch in SEPS:
                seg_chars.append("_")
            else:
                seg_chars.append(ch)
        else:
            if ch == "\x27":
                state = "single"
            elif ch == "\"":
                state = "double"
            elif ch == "\\":
                escaped = True
            elif ch in PLAIN_SEPS:
                emit(seg_chars)
                seg_chars = []
            else:
                seg_chars.append(ch)
        i += 1
    emit(seg_chars)

try:
    scan(cmd)
except BaseException:
    sys.stdout.write("__OCTO_SCAN_FAIL__\n")
' 2>/dev/null) || _OCTO_FAST_RC=$?
        if [[ "$_OCTO_FAST_RC" -ne 0 ]]; then
            _OCTO_FAST_SEGMENTS="__OCTO_SCAN_FAIL__"
        fi
    elif command -v node >/dev/null 2>&1; then
        _OCTO_USED_FAST_SCANNER=1
        _OCTO_FAST_SEGMENTS=$(printf '%s' "$INPUT" | node -e '
const fs = require("fs");
let data;
try {
    const raw = fs.readFileSync(0);
    if (!raw.length) process.exit(0);
    const decoded = new TextDecoder("utf-8", { fatal: true }).decode(raw);
    if (!decoded.trim()) process.exit(0);
    data = JSON.parse(decoded);
} catch {
    process.stdout.write("__OCTO_SCAN_FAIL__\n");
    process.exit(0);
}
const cmd = data && typeof data === "object" && data.tool_input && typeof data.tool_input === "object" && typeof data.tool_input.command === "string" ? data.tool_input.command : "";
if (!cmd) process.exit(0);
const SEPS = new Set([" ", "\t", ";", "&", "|", "(", ")", "{", "}", "\n"]);
const PLAIN_SEPS = new Set([";", "&", "|", "(", ")", "{", "}", "\n"]);
const HD_DELIM_SEPS = new Set([" ", "\t", ";", "&", "|", "<", ">", "(", ")"]);
function heredocSpec(line) {
    let state = "plain", escaped = false;
    for (let i = 0; i < line.length; i++) {
        const ch = line[i];
        if (escaped) { escaped = false; continue; }
        if (state === "single") { if (ch === "\x27") state = "plain"; }
        else if (state === "double") { if (ch === "\"") state = "plain"; else if (ch === "\\") escaped = true; }
        else {
            if (ch === "\x27") state = "single";
            else if (ch === "\"") state = "double";
            else if (ch === "\\") escaped = true;
            else if (ch === "#") { if (i === 0 || line[i - 1] === " " || line[i - 1] === "\t") return null; }
            else if (ch === "<") {
                if (line[i + 1] !== "<") continue;
                let j = i + 2, stripTabs = false, quoted = false, delim = "";
                if (line[j] === "-") { stripTabs = true; j++; }
                while (line[j] === " " || line[j] === "\t") j++;
                if (j >= line.length) return null;
                const q = line[j];
                if (q === "\x27" || q === "\"") {
                    quoted = true; j++;
                    while (j < line.length && line[j] !== q) { delim += line[j]; j++; }
                    if (j >= line.length) return null;
                } else {
                    while (j < line.length && !HD_DELIM_SEPS.has(line[j])) { delim += line[j]; j++; }
                }
                if (!delim) return null;
                return [delim, stripTabs, quoted];
            }
        }
    }
    return null;
}
function stripQuotedHeredocs(src) {
    const lines = src.split("\n");
    if (lines.length && lines[lines.length - 1] === "") lines.pop();
    const out = [];
    let delim = "", stripTabs = false, quoted = false;
    for (const line of lines) {
        if (delim) {
            const cand = stripTabs ? line.replace(/^\t+/, "") : line;
            if (cand === delim) { delim = ""; stripTabs = false; quoted = false; }
            out.push(quoted ? "" : line);
            continue;
        }
        out.push(line);
        const spec = heredocSpec(line);
        if (spec) [delim, stripTabs, quoted] = spec;
    }
    return out.join("\n");
}
function cmdSubEnd(src, start) {
    let state = "plain", escaped = false, depth = 1;
    for (let i = start; i < src.length; i++) {
        const ch = src[i];
        if (escaped) { escaped = false; continue; }
        if (state === "single") { if (ch === "\x27") state = "plain"; }
        else if (state === "double") {
            if (ch === "\"") state = "plain";
            else if (ch === "\\") escaped = true;
            else if (ch === "$" && src[i + 1] === "(") { depth++; i++; }
        } else if (state === "backtick") {
            if (ch === "`") state = "plain";
            else if (ch === "\\") escaped = true;
        } else {
            if (ch === "\x27") state = "single";
            else if (ch === "\"") state = "double";
            else if (ch === "`") state = "backtick";
            else if (ch === "\\") escaped = true;
            else if (ch === "(") depth++;
            else if (ch === ")") { depth--; if (depth === 0) return i; }
        }
    }
    return -1;
}
function backtickEnd(src, start) {
    let escaped = false;
    for (let i = start; i < src.length; i++) {
        const ch = src[i];
        if (escaped) escaped = false;
        else if (ch === "\\") escaped = true;
        else if (ch === "`") return i;
    }
    return -1;
}
function emit(seg) {
    if (seg && (seg.includes("codex") || seg.includes("qwen") || seg.includes("gemini"))) {
        process.stdout.write(seg + "\n");
    }
}
function scan(src) {
    src = stripQuotedHeredocs(src);
    let seg = "", state = "plain", escaped = false;
    for (let i = 0; i < src.length; i++) {
        const ch = src[i];
        if (escaped) {
            if (ch === "\n") {}
            else if (SEPS.has(ch)) seg += "_";
            else seg += ch;
            escaped = false;
            continue;
        }
        if (state !== "single" && ch === "$" && src[i + 1] === "(") {
            const end = cmdSubEnd(src, i + 2);
            if (end >= 0) { emit(seg); scan(src.slice(i + 2, end)); seg += "_"; i = end; continue; }
        }
        if (state !== "single" && ch === "`") {
            const end = backtickEnd(src, i + 1);
            if (end >= 0) { emit(seg); scan(src.slice(i + 1, end)); seg += "_"; i = end; continue; }
        }
        if (state === "single") {
            if (ch === "\x27") state = "plain";
            else seg += SEPS.has(ch) ? "_" : ch;
        } else if (state === "double") {
            if (ch === "\"") state = "plain";
            else if (ch === "\\") escaped = true;
            else seg += SEPS.has(ch) ? "_" : ch;
        } else {
            if (ch === "\x27") state = "single";
            else if (ch === "\"") state = "double";
            else if (ch === "\\") escaped = true;
            else if (PLAIN_SEPS.has(ch)) { emit(seg); seg = ""; }
            else seg += ch;
        }
    }
    emit(seg);
}
try {
    scan(cmd);
} catch {
    process.stdout.write("__OCTO_SCAN_FAIL__\n");
}
' 2>/dev/null) || _OCTO_FAST_RC=$?
        if [[ "$_OCTO_FAST_RC" -ne 0 ]]; then
            _OCTO_FAST_SEGMENTS="__OCTO_SCAN_FAIL__"
        fi
    fi
fi

# Extract command for the pure-Bash path when fast scanner was not used
COMMAND=""
if [[ "$_OCTO_USED_FAST_SCANNER" -eq 0 ]]; then
    if command -v jq &>/dev/null; then
        COMMAND=$(printf '%s' "$INPUT" | jq -r '.tool_input.command // ""' 2>/dev/null || echo "")
    else
        COMMAND=$(printf '%s' "$INPUT" | grep -o '"command":"[^"]*"' | head -1 | cut -d'"' -f4)
    fi
    [[ -z "$COMMAND" ]] && exit 0
fi

# Find the closing parenthesis for a $(...) command substitution. Parentheses
# inside quotes/backticks do not close the substitution; nested substitutions
# and grouping parentheses increase its depth. Bash 3.2 compatible.
_octo_command_sub_end() {
    local source="$1" start="$2" state="plain" escaped="false" depth=1
    local i char next

    for ((i = start; i < ${#source}; i++)); do
        char="${source:i:1}"
        next="${source:i+1:1}"

        if [[ "$escaped" == "true" ]]; then
            escaped="false"
            continue
        fi

        case "$state" in
            single)
                [[ "$char" == "'" ]] && state="plain"
                ;;
            double)
                case "$char" in
                    '"') state="plain" ;;
                    "\\") escaped="true" ;;
                    '$')
                        if [[ "$next" == '(' ]]; then
                            depth=$((depth + 1))
                            i=$((i + 1))
                        fi
                        ;;
                esac
                ;;
            backtick)
                case "$char" in
                    '`') state="plain" ;;
                    "\\") escaped="true" ;;
                esac
                ;;
            plain)
                case "$char" in
                    "'") state="single" ;;
                    '"') state="double" ;;
                    '`') state="backtick" ;;
                    "\\") escaped="true" ;;
                    '(') depth=$((depth + 1)) ;;
                    ')')
                        depth=$((depth - 1))
                        if [[ $depth -eq 0 ]]; then
                            printf '%s\n' "$i"
                            return 0
                        fi
                        ;;
                esac
                ;;
        esac
    done

    return 1
}

_octo_backtick_end() {
    local source="$1" start="$2" escaped="false" i char

    for ((i = start; i < ${#source}; i++)); do
        char="${source:i:1}"
        if [[ "$escaped" == "true" ]]; then
            escaped="false"
        elif [[ "$char" == "\\" ]]; then
            escaped="true"
        elif [[ "$char" == '`' ]]; then
            printf '%s\n' "$i"
            return 0
        fi
    done

    return 1
}

# Print the delimiter, tab-stripping flag, and quoting flag for the first
# heredoc operator that appears in executable shell syntax on a line. Operators
# inside quotes and comments are data, not syntax.
_octo_heredoc_spec() {
    local line="$1" state="plain" escaped="false"
    local i char next previous j strip_tabs="false" quote delimiter="" quoted="false"

    for ((i = 0; i < ${#line}; i++)); do
        char="${line:i:1}"
        next="${line:i+1:1}"
        previous="${line:i-1:1}"

        if [[ "$escaped" == "true" ]]; then
            escaped="false"
            continue
        fi

        case "$state" in
            single)
                [[ "$char" == "'" ]] && state="plain"
                ;;
            double)
                case "$char" in
                    '"') state="plain" ;;
                    "\\") escaped="true" ;;
                esac
                ;;
            plain)
                case "$char" in
                    "'") state="single" ;;
                    '"') state="double" ;;
                    "\\") escaped="true" ;;
                    '#')
                        if [[ $i -eq 0 || "$previous" == ' ' || "$previous" == $'\t' ]]; then
                            return 1
                        fi
                        ;;
                    '<')
                        [[ "$next" == '<' ]] || continue
                        j=$((i + 2))
                        if [[ "${line:j:1}" == '-' ]]; then
                            strip_tabs="true"
                            j=$((j + 1))
                        fi
                        while [[ "${line:j:1}" == ' ' || "${line:j:1}" == $'\t' ]]; do
                            j=$((j + 1))
                        done
                        quote="${line:j:1}"
                        if [[ "$quote" == "'" || "$quote" == '"' ]]; then
                            quoted="true"
                            j=$((j + 1))
                            while [[ $j -lt ${#line} && "${line:j:1}" != "$quote" ]]; do
                                delimiter="${delimiter}${line:j:1}"
                                j=$((j + 1))
                            done
                            [[ $j -lt ${#line} ]] || return 1
                        else
                            while [[ $j -lt ${#line} ]]; do
                                char="${line:j:1}"
                                case "$char" in
                                    ' '|$'\t'|';'|'&'|'|'|'<'|'>'|'('|')') break ;;
                                    *) delimiter="${delimiter}${char}" ;;
                                esac
                                j=$((j + 1))
                            done
                        fi
                        [[ -n "$delimiter" ]] || return 1
                        printf '%s|%s|%s\n' "$delimiter" "$strip_tabs" "$quoted"
                        return 0
                        ;;
                esac
                ;;
        esac
    done

    return 1
}

# Quoted heredoc bodies do not perform shell expansion. Remove only those
# bodies before command segmentation so documentation and source code cannot be
# mistaken for provider execution. Keep the command line and terminator as
# separators, and leave unquoted heredocs untouched because they may execute
# command substitutions.
_octo_strip_quoted_heredoc_bodies() {
    local source="$1" line spec delimiter="" strip_tabs="false" quoted="false" candidate

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ -n "$delimiter" ]]; then
            candidate="$line"
            [[ "$strip_tabs" == "true" ]] && candidate="${candidate#"${candidate%%[!$'\t']*}"}"
            if [[ "$candidate" == "$delimiter" ]]; then
                delimiter=""
                strip_tabs="false"
                quoted="false"
            fi
            if [[ "$quoted" == "true" ]]; then
                printf '\n'
            else
                printf '%s\n' "$line"
            fi
            continue
        fi

        printf '%s\n' "$line"
        if spec=$(_octo_heredoc_spec "$line"); then
            delimiter="${spec%%|*}"
            spec="${spec#*|}"
            strip_tabs="${spec%%|*}"
            quoted="${spec##*|}"
        fi
    done <<< "$source"
}

# Emit shell command segments, one per line. Quoted text remains a single
# sanitized word, so a quoted executable is visible without treating provider
# names in prompt/data strings as command positions. Command substitutions are
# scanned recursively because they execute even inside double quotes.
_octo_command_segments() {
    local source segment="" state="plain" escaped="false"
    local i char next end inner

    source=$(_octo_strip_quoted_heredoc_bodies "$1")

    for ((i = 0; i < ${#source}; i++)); do
        char="${source:i:1}"
        next="${source:i+1:1}"

        if [[ "$escaped" == "true" ]]; then
            # An unquoted backslash preserves the next character as part of the
            # same shell word. Keep ordinary characters (`q\wen` -> `qwen`),
            # but use a non-separator placeholder when the escaped character
            # would otherwise create a false token boundary.
            case "$char" in
                $'\n') ;;
                ' '|$'\t'|';'|'&'|'|'|'('|')'|'{'|'}') segment="${segment}_" ;;
                *) segment="${segment}${char}" ;;
            esac
            escaped="false"
            continue
        fi

        if [[ "$state" != "single" && "$char" == '$' && "$next" == '(' ]]; then
            if end=$(_octo_command_sub_end "$source" "$((i + 2))"); then
                printf '%s\n' "$segment"
                inner="${source:i+2:end-i-2}"
                _octo_command_segments "$inner"
                segment="${segment}_"
                i="$end"
                continue
            fi
        fi

        if [[ "$state" != "single" && "$char" == '`' ]]; then
            if end=$(_octo_backtick_end "$source" "$((i + 1))"); then
                printf '%s\n' "$segment"
                inner="${source:i+1:end-i-1}"
                _octo_command_segments "$inner"
                segment="${segment}_"
                i="$end"
                continue
            fi
        fi

        case "$state" in
            single)
                if [[ "$char" == "'" ]]; then
                    state="plain"
                else
                    case "$char" in
                        ' '|$'\t'|';'|'&'|'|'|'('|')'|'{'|'}'|$'\n') segment="${segment}_" ;;
                        *) segment="${segment}${char}" ;;
                    esac
                fi
                ;;
            double)
                if [[ "$char" == '"' ]]; then
                    state="plain"
                elif [[ "$char" == "\\" ]]; then
                    escaped="true"
                else
                    case "$char" in
                        ' '|$'\t'|';'|'&'|'|'|'('|')'|'{'|'}'|$'\n') segment="${segment}_" ;;
                        *) segment="${segment}${char}" ;;
                    esac
                fi
                ;;
            plain)
                case "$char" in
                    "'") state="single" ;;
                    '"') state="double" ;;
                    "\\") escaped="true" ;;
                    ';'|'&'|'|'|'('|')'|'{'|'}'|$'\n')
                        printf '%s\n' "$segment"
                        segment=""
                        ;;
                    *) segment="${segment}${char}" ;;
                esac
                ;;
        esac
    done

    printf '%s\n' "$segment"
}

_OCTO_DETECTED_PROVIDER=""
_octo_segment_provider() {
    local segment="$1" token="" provider="" first_arg=""
    local saw_env="false" saw_command="false" saw_exec="false"
    _OCTO_DETECTED_PROVIDER=""

    # Shell word splitting is intentional here; glob expansion is not.
    set -f
    # shellcheck disable=SC2086
    set -- $segment
    set +f

    while [[ $# -gt 0 ]]; do
        token="$1"
        shift

        case "$token" in
            if|then|elif|else|while|until|do|!|time)
                continue
                ;;
            env)
                saw_env="true"
                continue
                ;;
            command)
                saw_command="true"
                continue
                ;;
            exec)
                saw_exec="true"
                continue
                ;;
            -v|-V)
                # `command -v/-V provider` is harmless introspection.
                [[ "$saw_command" == "true" ]] && return 1
                [[ "$saw_env" == "true" ]] && continue
                return 1
                ;;
            -p|--)
                # Both are valid `command` prefixes; env/exec accept `--`.
                if [[ "$saw_command" == "true" || "$saw_env" == "true" || "$saw_exec" == "true" ]]; then
                    continue
                fi
                return 1
                ;;
            -a)
                # `exec -a name command` supplies an alternate argv[0].
                if [[ "$saw_exec" == "true" && $# -gt 0 ]]; then
                    shift
                    continue
                fi
                return 1
                ;;
            -c|-l)
                [[ "$saw_exec" == "true" ]] && continue
                return 1
                ;;
            -*)
                [[ "$saw_env" == "true" ]] && continue
                return 1
                ;;
            [A-Za-z_][A-Za-z0-9_]*=*)
                continue
                ;;
            nohup)
                continue
                ;;
            *)
                provider="${token##*/}"
                first_arg="${1:-}"
                break
                ;;
        esac
    done

    case "$provider" in
        qwen|gemini)
            case "$first_arg" in
                --version|--help|-h|-v|version|help)
                    return 1
                    ;;
            esac
            _OCTO_DETECTED_PROVIDER="$provider"
            return 0
            ;;
        codex)
            # Only skip recognized root options with known arity. Keep this
            # list in sync with runtime/hooks/guard.mjs.
            local -a root_args=("$@")
            local option value
            local k=0
            while [[ $k -lt ${#root_args[@]} ]]; do
                option="${root_args[k]}"
                # Quoting is lost during segmentation, and shell expansions
                # and redirections can change which words become arguments.
                case "$option" in *[\$\*\?\[\<\>]*) break ;; esac
                case "${option%%=*}" in
                    -i|--image)
                        # A separate image list can swallow the subcommand.
                        [[ "$option" == *=?* ]] || break
                        k=$((k + 1))
                        ;;
                    -c|--config|--enable|--disable|-m|--model|-p|--profile|-s|--sandbox|\
                    -C|--cd|--add-dir|--local-provider)
                        if [[ "$option" == *=* ]]; then
                            k=$((k + 1))
                        else
                            value="${root_args[k+1]:-}"
                            case "$value" in ''|-*|*[\$\*\?\[\<\>]*) break ;; esac
                            k=$((k + 2))
                        fi
                        ;;
                    --oss|--strict-config|--search)
                        [[ "$option" != *=* ]] || break
                        k=$((k + 1))
                        ;;
                    *) break ;;
                esac
            done
            local root_arg="${root_args[k]:-}" next_arg="${root_args[k+1]:-}"
            # Subcommands that run to completion without a TTY. Bare prompts,
            # the interactive entry points (resume, fork, app, cloud, agents),
            # the long-running servers and anything unknown stay blocked.
            case "$root_arg" in
                exec|e|review|--version|-V|--help|-h|help|login|logout|auth|completion|\
                mcp|plugin|doctor|features|apply|a|sandbox|debug|archive|unarchive|\
                queue|migrate-rollouts)
                    return 1
                    ;;
            esac
            # `app-server` itself is a long-running server, but its schema
            # generators write files and exit.
            if [[ "$root_arg" == "app-server" ]]; then
                case "$next_arg" in
                    generate-json-schema|generate-ts) return 1 ;;
                esac
            fi
            # `--help`/`-h` anywhere before `--` prints help and exits. After
            # `--`, Codex reads it as the prompt and opens the TUI.
            while [[ $# -gt 0 ]]; do
                case "$1" in
                    --) break ;;
                    --help|-h) return 1 ;;
                esac
                shift
            done
            _OCTO_DETECTED_PROVIDER="$provider"
            return 0
            ;;
    esac

    return 1
}

DIRECT_PROVIDER=""
if [[ "$_OCTO_USED_FAST_SCANNER" -eq 1 ]]; then
    case $'\n'"$_OCTO_FAST_SEGMENTS"$'\n' in
        *$'\n__OCTO_SCAN_FAIL__\n'*)
            cat <<'BLOCK'
{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"BLOCKED: direct provider CLI guard scanner could not safely parse the Bash command payload (fail-closed)."}}
BLOCK
            exit 0
            ;;
    esac
    if [[ -n "$_OCTO_FAST_SEGMENTS" ]]; then
        while IFS= read -r segment; do
            case "$segment" in
                *codex*|*qwen*|*gemini*)
                    if _octo_segment_provider "$segment"; then
                        DIRECT_PROVIDER="$_OCTO_DETECTED_PROVIDER"
                        break
                    fi
                    ;;
            esac
        done <<< "$_OCTO_FAST_SEGMENTS"
    fi
else
    while IFS= read -r segment; do
        case "$segment" in
            *codex*|*qwen*|*gemini*)
                if _octo_segment_provider "$segment"; then
                    DIRECT_PROVIDER="$_OCTO_DETECTED_PROVIDER"
                    break
                fi
                ;;
        esac
    done < <(_octo_command_segments "$COMMAND")
fi

if [[ "$DIRECT_PROVIDER" == "codex" ]]; then
    cat <<'BLOCK'
{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"BLOCKED: bare `codex \"prompt\"` launches interactive TUI and fails without a TTY. Flags such as `--approval-mode`, `--full-auto`, `-q`, and `--quiet` are not valid for current non-interactive Codex dispatch.\n\nUse `codex exec` instead:\n```bash\ncodex exec --skip-git-repo-check \"YOUR PROMPT\"\n```\n\nWith model: `codex exec --skip-git-repo-check --model gpt-5.4 \"YOUR PROMPT\"`\n\nFor long prompts, pipe stdin to `codex exec --skip-git-repo-check -`."}}
BLOCK
    exit 0
fi

if [[ "$DIRECT_PROVIDER" == "qwen" ]]; then
    cat <<'BLOCK'
{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"BLOCKED: direct Qwen CLI prompt dispatch bypasses Octopus provider admission and authentication checks. If Qwen OAuth is absent or expired, the CLI opens chat.qwen.ai and waits for interactive authorization.\n\nRun the workflow through an Octopus command or skill so Qwen is invoked non-interactively only after authentication is validated. Use `qwen --version` or `qwen --help` only for harmless inspection."}}
BLOCK
    exit 0
fi

if [[ "$DIRECT_PROVIDER" == "gemini" ]]; then
    cat <<'BLOCK'
{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"BLOCKED: the direct Gemini CLI individual client is retired and must not be dispatched by Octopus workflows. It can trigger obsolete OAuth/keychain flows before failing.\n\nUse the Antigravity provider through an Octopus command or skill. `gemini --version` and `gemini --help` remain available for harmless inspection."}}
BLOCK
    exit 0
fi

: # pass-through — current hook schema treats silence as continue
