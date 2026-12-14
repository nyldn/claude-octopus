#!/bin/bash
# Native Windows has no supported Octopus runtime.
case "$(uname -s 2>/dev/null)" in
    MINGW*|MSYS*|CYGWIN*) exit 0 ;;
esac
# Claude Octopus Statusline Auto-Repair
# ═══════════════════════════════════════════════════════════════════════════════
# Standalone helper: refreshes ~/.claude-octopus/statusline.sh from the plugin
# for an existing Octopus statusline install. It never edits settings.json;
# run `octopus statusline migrate` for that. SessionStart no longer calls it.

set -euo pipefail
# EXIT trap — emits diagnostic stderr ONLY when the hook exits non-zero, so
# the Claude Code harness error "No stderr output" can never recur. EXIT (not
# ERR) avoids over-firing on intermediate `grep -o`/`cmd | ...` inside $() that
# the hook's logic already handles. See issue #313.
_octo_hook_exit() { local c=$?; if [[ $c -ne 0 ]]; then echo "[hook:$(basename "$0")] exit $c" >&2 2>/dev/null || true; fi; return 0; }
trap _octo_hook_exit EXIT


_octo_expand_home() {
    local dir="$1"
    if [[ -n "${HOME:-}" ]]; then
        case "$dir" in
            [~]) printf '%s\n' "$HOME" ;;
            [~]/*) printf '%s\n' "${HOME%/}/${dir#\~/}" ;;
            *) printf '%s\n' "$dir" ;;
        esac
    else
        printf '%s\n' "$dir"
    fi
}

PLUGIN_DIR="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
RESOLVER_SRC="${PLUGIN_DIR}/hooks/statusline-resolver.sh"
RESOLVER_DST="$HOME/.claude-octopus/statusline.sh"
_octo_claude_cfg="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
if [[ -n "${CLAUDE_CONFIG_DIR:-}" ]]; then
    _octo_claude_cfg="$(_octo_expand_home "$CLAUDE_CONFIG_DIR")"
fi
SETTINGS="${_octo_claude_cfg%/}/settings.json"

# rename(2) with $2 as an exact pathname: a directory at $2 fails (EISDIR) instead of receiving $1.
octo_rename_exact() {
    if command -v node >/dev/null 2>&1; then
        node -e 'require("node:fs").renameSync(process.argv[1], process.argv[2])' "$1" "$2" 2>/dev/null
    elif command -v python3 >/dev/null 2>&1; then
        python3 -I -c 'import os, sys; os.rename(sys.argv[1], sys.argv[2])' "$1" "$2" 2>/dev/null
    elif command -v perl >/dev/null 2>&1; then
        perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' "$1" "$2"
    else
        # GNU mv -T; BSD mv rejects -T without moving anything.
        mv -T -f "$1" "$2" 2>/dev/null
    fi
}

# Never write through a symlink or into a directory at the destination.
[[ -L "$RESOLVER_DST" || -d "$RESOLVER_DST" ]] && exit 0

# True when cmd is one simple command whose program (after VAR=x, env, bash, or sh) is an
# Octopus script. Bash 3.2 port of shellWords and invokedOctopusScript in statusline-migrate.mjs.
command_is_octopus() {
    local s="$1" n=${#1} i=0 c d q cur="" in=0 re='^[A-Za-z_][A-Za-z0-9_]*='
    local -a words=()
    [[ "$s" != *$'\n'* && "$s" != *$'\r'* ]] || return 1
    while (( i < n )); do
        c="${s:i:1}"
        case "$c" in
            "'")
                q="${s:i+1}"
                [[ "$q" == *"'"* ]] || return 1
                q="${q%%\'*}"
                cur="$cur$q"; in=1; i=$(( i + 1 + ${#q} )) ;;
            '"')
                in=1
                while :; do
                    i=$(( i + 1 ))
                    (( i < n )) || return 1
                    d="${s:i:1}"
                    case "$d" in
                        '"') break ;;
                        '`') return 1 ;;
                        \$) [[ "${s:i+1:1}" != '(' ]] || return 1 ;;
                        \\) case "${s:i+1:1}" in '"'|\\|\$|'`') i=$(( i + 1 )); d="${s:i:1}" ;; esac ;;
                    esac
                    cur="$cur$d"
                done ;;
            \\)
                (( i + 1 < n )) || return 1
                i=$(( i + 1 )); cur="$cur${s:i:1}"; in=1 ;;
            ' '|$'\t')
                (( in )) && words[${#words[@]}]="$cur"
                cur=""; in=0 ;;
            ';'|'&'|'|'|'<'|'>'|'('|')'|'`') return 1 ;;
            *)
                (( in )) || [[ "$c" != '#' ]] || break
                [[ "$c" != \$ || "${s:i+1:1}" != '(' ]] || return 1
                cur="$cur$c"; in=1 ;;
        esac
        i=$(( i + 1 ))
    done
    (( in )) && words[${#words[@]}]="$cur"
    n=${#words[@]}; i=0
    while (( i < n )) && [[ "${words[i]}" =~ $re ]]; do i=$(( i + 1 )); done
    if [[ "${words[i]-}" == env || "${words[i]-}" == /usr/bin/env ]]; then
        i=$(( i + 1 ))
        while (( i < n )) && [[ "${words[i]}" =~ $re ]]; do i=$(( i + 1 )); done
    fi
    case "${words[i]-}" in bash|sh|/bin/bash|/bin/sh|/usr/bin/bash|/usr/bin/sh) i=$(( i + 1 )) ;; esac
    case "${words[i]-}" in
        hooks/octopus-statusline.sh|*/hooks/octopus-statusline.sh) return 0 ;;
        \~/.claude-octopus/statusline.sh|\$HOME/.claude-octopus/statusline.sh|\$\{HOME\}/.claude-octopus/statusline.sh) return 0 ;;
        /*/.claude-octopus/statusline.sh) return 0 ;;
    esac
    return 1
}

# True when the top-level statusLine entry itself invokes an Octopus statusline script.
statusline_is_octopus() {
    [[ -f "$SETTINGS" ]] || return 1
    local migrate="${PLUGIN_DIR}/scripts/statusline-migrate.mjs"
    if command -v node >/dev/null 2>&1 && [[ -f "$migrate" ]]; then
        # Exact top-level result; JSON output would also echo the statusLine itself.
        node --input-type=module -e '
import { pathToFileURL } from "node:url";
const { migrateStatusline } = await import(pathToFileURL(process.argv[1]).href);
process.exit(migrateStatusline({ mode: "band", settingsPath: process.argv[2] }).status === "migrated" ? 0 : 1);
' "$migrate" "$SETTINGS" 2>/dev/null
        return
    fi
    # Without Node, a strict JSON parser extracts only the top-level command statusLine.
    local cmd
    if command -v jq >/dev/null 2>&1; then
        cmd="$(jq -r 'if type != "object" then empty
            elif (.statusLine | type) == "string" then .statusLine
            elif (.statusLine | type) == "object" and .statusLine.type == "command" and (.statusLine.command | type) == "string" then .statusLine.command
            else empty end | select(test("[\r\n]") | not)' "$SETTINGS" 2>/dev/null)" || return 1
    elif command -v python3 >/dev/null 2>&1; then
        cmd="$(python3 -I -c '
import json, sys
d = json.load(open(sys.argv[1], encoding="utf-8-sig"))
s = d.get("statusLine") if isinstance(d, dict) else None
c = s if isinstance(s, str) else s.get("command") if isinstance(s, dict) and s.get("type") == "command" else None
if not isinstance(c, str) or "\n" in c or "\r" in c:
    sys.exit(1)
print(c)
' "$SETTINGS" 2>/dev/null)" || return 1
    else
        # shortcut: with no Node, jq, or python3, fail closed rather than guess from raw text.
        return 1
    fi
    command_is_octopus "$cmd"
}

# Do not install or configure a statusline merely because Octopus is present.
# Refresh only an existing Octopus statusline installation or statusLine entry.
[[ -f "$RESOLVER_DST" ]] || statusline_is_octopus || exit 0

# ── Install/update the resolver if missing or outdated ───────────────────────
if [[ -f "$RESOLVER_SRC" ]] && ! diff -q "$RESOLVER_SRC" "$RESOLVER_DST" &>/dev/null; then
    mkdir -p "$(dirname "$RESOLVER_DST")"
    # Rename over the destination so a symlink planted after the check is replaced, not followed.
    tmp="$(mktemp "$(dirname "$RESOLVER_DST")/.statusline.sh.XXXXXX")"
    if ! cp "$RESOLVER_SRC" "$tmp" || ! chmod 755 "$tmp"; then rm -f "$tmp"; exit 1; fi
    if [[ -L "$RESOLVER_DST" || -d "$RESOLVER_DST" ]]; then rm -f "$tmp"; exit 0; fi
    # Exact-pathname rename: a directory planted after the check fails instead of receiving tmp.
    if ! octo_rename_exact "$tmp" "$RESOLVER_DST"; then rm -f "$tmp"; exit 1; fi
fi

: # pass-through — current hook schema treats silence as continue
exit 0
