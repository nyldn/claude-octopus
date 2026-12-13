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


PLUGIN_DIR="${CLAUDE_PLUGIN_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
RESOLVER_SRC="${PLUGIN_DIR}/hooks/statusline-resolver.sh"
RESOLVER_DST="$HOME/.claude-octopus/statusline.sh"
SETTINGS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"

# Never write through a symlink or into a directory at the destination.
[[ -L "$RESOLVER_DST" || -d "$RESOLVER_DST" ]] && exit 0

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
    # One simple command whose program (optionally via bash or sh) is an Octopus script.
    [[ "$cmd" != *[\;\&\|\<\>\(\)\`#]* && "$cmd" != *'$('* ]] || return 1
    printf '%s' "$cmd" | grep -qE "^[[:space:]]*(((/usr)?/bin/)?(bash|sh)[[:space:]]+)?[\"']?((~|\\\$HOME|\\\$\{HOME\}|/[^[:space:]\"']*)/\.claude-octopus/statusline\.sh|([^[:space:]\"']*/)?hooks/octopus-statusline\.sh)[\"']?([[:space:]]|$)"
}

# Do not install or configure a statusline merely because Octopus is present.
# Refresh only an existing Octopus statusline installation or statusLine entry.
[[ -f "$RESOLVER_DST" ]] || statusline_is_octopus || exit 0

# ── Install/update the resolver if missing or outdated ───────────────────────
if [[ -f "$RESOLVER_SRC" ]] && ! diff -q "$RESOLVER_SRC" "$RESOLVER_DST" &>/dev/null; then
    mkdir -p "$(dirname "$RESOLVER_DST")"
    # Rename over the destination so a symlink planted after the check is replaced, not followed.
    tmp="$(mktemp "$(dirname "$RESOLVER_DST")/.statusline.sh.XXXXXX")"
    cp "$RESOLVER_SRC" "$tmp"
    chmod 755 "$tmp"
    # Re-check right before the rename: mv into a directory would nest the temp file.
    if [[ -L "$RESOLVER_DST" || -d "$RESOLVER_DST" ]]; then rm -f "$tmp"; exit 0; fi
    mv -f "$tmp" "$RESOLVER_DST"
fi

: # pass-through — current hook schema treats silence as continue
exit 0
