#!/bin/bash
# Native Windows has no supported Octopus runtime.
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) exit 0 ;;
esac
# Claude Octopus Careful Mode Hook (v9.8.0)
# PreToolUse hook on Bash that warns before destructive command patterns.
# Activated by /octo:careful command (writes state file).
# Emits permissionDecision: ask under Claude, deny under Codex; silence continues.
#
# Kill switch: OCTO_CAREFUL_MODE=off — disables all destructive command checks
set -euo pipefail
# Match with here-strings, not `echo | grep -q`: an early match closes the pipe, and
# pipefail then reports the writer's SIGPIPE as "no match", hiding a dangerous command.
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur. EXIT (not
# ERR) avoids over-firing on intermediate `grep -o`/`cmd | ...` inside $() that
# the hook's logic already handles. See issue #313.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT

_HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$_HOOK_DIR/../scripts/lib/session-id.sh" 2>/dev/null || true

# Kill switch — respect user's choice to disable careful mode entirely
# (careful mode is opt-in via /octo:careful; OCTO_CAREFUL_MODE=off is the dedicated off-switch)
[[ "${OCTO_CAREFUL_MODE:-on}" == "off" ]] && exit 0

# Read tool input from stdin
if command -v timeout &>/dev/null; then
    INPUT=$(timeout 3 cat 2>/dev/null || true)
else
    INPUT=$(cat 2>/dev/null || true)
fi
[[ -z "$INPUT" ]] && INPUT='{}'

# Check if careful mode is active
if declare -f octo_session_state_file >/dev/null 2>&1; then
    STATE_FILE=$(octo_session_state_file "careful" "txt" "$INPUT")
else
    _octo_state_dir="${OCTOPUS_GUARD_STATE_DIR:-/tmp}"
    while [[ "$_octo_state_dir" != "/" && "$_octo_state_dir" == */ ]]; do
        _octo_state_dir="${_octo_state_dir%/}"
    done
    STATE_FILE="${_octo_state_dir%/}/octopus-careful-${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-$$}}.txt"
fi
if [[ ! -f "$STATE_FILE" ]]; then
    : # pass-through — current hook schema treats silence as continue
    exit 0
fi

_octo_invalid_input() {
    printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Careful mode could not validate the tool input. Check that Python 3 is installed and the hook input is valid JSON before retrying."}}'
    exit 0
}
# _octo_careful_decision: Emit a host-compatible decision without executing the supplied command.
_octo_careful_decision() {
    python3 "$_HOOK_DIR/safety-contract.py" careful-decision "$1" 2>/dev/null || _octo_invalid_input
}

# Codex calls exec_command Bash in PreToolUse, just as Claude does.
# Parse JSON structurally so whitespace and escaped quotes retain their meaning.
TOOL_NAME=$(printf '%s' "$INPUT" | python3 "$_HOOK_DIR/safety-contract.py" field tool_name 2>/dev/null) || _octo_invalid_input
[[ "$TOOL_NAME" == "Bash" ]] || exit 0
COMMAND=$(printf '%s' "$INPUT" | python3 "$_HOOK_DIR/safety-contract.py" field command 2>/dev/null) || _octo_invalid_input
CHECK_TEXT="$COMMAND"
[[ -n "$CHECK_TEXT" ]] || exit 0

# ── Destructive pattern checks ────────────────────────────────────────

# 1. rm -rf: check every executable statement and target, including -fr.
# Safe-only targets: node_modules dist .next __pycache__ build coverage .turbo.
# A safe target never exempts another target or a later shell statement.
RM_RISK=$(printf '%s' "$INPUT" | python3 "$_HOOK_DIR/safety-contract.py" careful-rm 2>/dev/null) || _octo_invalid_input
case "$RM_RISK" in
    safe|unsafe) ;;
    *) _octo_invalid_input ;;
esac
if [[ "$RM_RISK" == "unsafe" ]]; then
    _octo_careful_decision 'Careful mode requires review: recursive deletion or unclassified executable input.'
    exit 0
fi

# 2. SQL destructive operations. A SQL-looking string alone is not execution: source
# searches and output commands routinely contain examples such as `DROP TABLE` and
# `TRUNCATE users`. Gate only when the statement is either a direct shell command or
# appears alongside a known SQL client. This keeps read-only grep/rg/printf commands
# quiet while retaining coverage for client flags, stdin pipes, and heredocs.
_octo_drop_pat='DROP\s+(TABLE|DATABASE)(\s+IF\s+EXISTS)?(\s+["'\''`]?[[:alnum:]_.$-]+["'\''`]?)?'
_octo_truncate_pat='TRUNCATE\s+["'\''`]?[[:alnum:]_.$-]+["'\''`]?(\s+["'\''`]?[[:alnum:]_.$-]+["'\''`]?)?'
_octo_sql_pat="${_octo_drop_pat}|${_octo_truncate_pat}"
_octo_sql_client_pat='(^|[;&|][[:space:]]*)((sudo|command|env)[[:space:]]+)?([[:alpha:]_][[:alnum:]_]*=[^[:space:]]+[[:space:]]+)*(psql|mysql|mariadb|sqlite3|sqlcmd|cockroach\s+sql)([[:space:]]|$)'
_octo_direct_sql_pat="^[[:space:]]*(${_octo_sql_pat})"

# ERE alternation alone cannot distinguish `TRUNCATE TABLE foo` from the
# incomplete `TRUNCATE TABLE`: the optional TABLE branch can backtrack and
# consume TABLE as the identifier. Inspect candidate tokens so TABLE requires a
# third token, while `TRUNCATE users` and quoted identifiers remain protected.
_octo_has_destructive_sql() {
    local drop_matches truncate_matches
    drop_matches=$(echo "$CHECK_TEXT" | grep -oiE "$_octo_drop_pat" || true)
    if [[ -n "$drop_matches" ]] && awk '
        {
            if (NF < 3) next
            if (tolower($3) == "if") {
                if (NF < 5 || tolower($4) != "exists") next
                target = $5
            } else {
                target = $3
            }
            quote = substr(target, 1, 1)
            apostrophe = sprintf("%c", 39)
            if ((quote == "\"" || quote == "`" || quote == apostrophe) &&
                substr(target, length(target), 1) != quote) next
            found = 1
            exit
        }
        END { exit(found ? 0 : 1) }
    ' <<< "$drop_matches"; then
        return 0
    fi
    truncate_matches=$(echo "$CHECK_TEXT" | grep -oiE "$_octo_truncate_pat" || true)
    [[ -n "$truncate_matches" ]] || return 1
    awk '
        {
            raw = $2
            token = tolower(raw)
            gsub(/^["`]/, "", token)
            gsub(/["`;]$/, "", token)
            apostrophe = sprintf("%c", 39)
            first = substr(raw, 1, 1)
            quoted = (first == "\"" || first == "`" || first == apostrophe)
            if (token == "table" && !quoted && NF < 3) next
            target = (token == "table" && !quoted) ? $3 : $2
            quote = substr(target, 1, 1)
            if ((quote == "\"" || quote == "`" || quote == apostrophe) &&
                substr(target, length(target), 1) != quote) next
            found = 1
            exit
        }
        END { exit(found ? 0 : 1) }
    ' <<< "$truncate_matches"
}

if _octo_has_destructive_sql \
    && { grep -qiE "$_octo_sql_client_pat" <<< "$CHECK_TEXT" \
        || grep -qiE "$_octo_direct_sql_pat" <<< "$CHECK_TEXT"; }; then
    matched=$(grep -oiE "$_octo_sql_pat" <<< "$CHECK_TEXT" | head -1 || true)
    _octo_careful_decision "Destructive SQL detected: ${matched}. This permanently destroys data."
    exit 0
fi

# git accepts global options before the subcommand (`git -C repo push`,
# `git -c key=val reset`, `git --no-pager ...`). Skip them so the subcommand
# checks below still see the destructive command.
_octo_git='git(\s+(-[Cc]\s+[^[:space:];&|]+|--(git-dir|work-tree|namespace)(=|\s+)[^[:space:];&|]+|--?[[:alpha:]][[:alnum:]-]*(=[^[:space:];&|]*)?))*'

# 3. git push --force / -f
# `-f` must be matched as a standalone flag token. The previous `.*-f` matched
# any branch name containing "-f" (e.g. `git push origin release-final`), so
# ordinary pushes were flagged as force pushes.
if grep -qE "${_octo_git}"'\s+push\s+([^|;&]*\s)?(-[a-zA-Z]*f|--force(-with-lease)?(=[^ ]*)?)(\s|$)' <<< "$CHECK_TEXT"; then
    _octo_careful_decision 'Destructive command detected: git push --force. This rewrites remote history and can cause data loss for collaborators.'
    exit 0
fi

# 4. git reset --hard
if grep -qE "${_octo_git}"'\s+reset\s+--hard' <<< "$CHECK_TEXT"; then
    _octo_careful_decision 'Destructive command detected: git reset --hard. This discards all uncommitted changes.'
    exit 0
fi

# 5. git checkout . / git restore . — only the WHOLE-TREE discard (`.` or bare `./`)
# should warn "discards all unstaged changes". Bare `\.` also matched a single dotfile
# (`git checkout .gitignore`), and `\.(/)` also matched a `./`-prefixed single path
# (`git checkout ./.gitignore`, `git restore ./.env`) — both discard one file, not all.
# Allow shell-equivalent quoting and `--`, but require the dot path to end at a
# shell boundary so dotfiles and `./subpaths` remain quiet.
if grep -qE "${_octo_git}\\s+(checkout|restore)\\s+(--\\s+)?[\"']?\\.(/)?[\"']?([[:space:];|&]|$)" <<< "$CHECK_TEXT"; then
    _octo_careful_decision 'Destructive command detected: git checkout/restore. This discards all unstaged changes.'
    exit 0
fi

# 6. kubectl delete
if grep -qE 'kubectl\s+delete' <<< "$CHECK_TEXT"; then
    _octo_careful_decision 'Destructive command detected: kubectl delete. This removes Kubernetes resources.'
    exit 0
fi

# 7. docker rm -f / docker system prune
if grep -qE 'docker\s+rm\s+-f|docker\s+system\s+prune' <<< "$CHECK_TEXT"; then
    matched=$(grep -oE 'docker\s+(rm\s+-f|system\s+prune)' <<< "$CHECK_TEXT" | head -1 || true)
    _octo_careful_decision "Destructive command detected: ${matched}. This forcefully removes Docker resources."
    exit 0
fi

# All checks passed
: # pass-through — current hook schema treats silence as continue
exit 0
