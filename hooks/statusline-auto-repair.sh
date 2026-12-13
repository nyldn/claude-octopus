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

# Never write through a symlink: cp would overwrite whatever it points at.
[[ -L "$RESOLVER_DST" ]] && exit 0

# True when the statusLine entry itself invokes an Octopus statusline script.
statusline_is_octopus() {
    [[ -f "$SETTINGS" ]] || return 1
    if command -v node >/dev/null 2>&1 && [[ -f "${PLUGIN_DIR}/scripts/statusline-migrate.mjs" ]]; then
        node "${PLUGIN_DIR}/scripts/statusline-migrate.mjs" migrate --mode band --dry-run --json --settings="$SETTINGS" 2>/dev/null \
            | grep -q '"status": "migrated"'
        return
    fi
    # shortcut: without Node, match only the statusLine value text; upgrade if Node becomes mandatory.
    grep -oE '"statusLine"[[:space:]]*:[[:space:]]*("([^"\\]|\\.)*"|\{[^}]*\})' "$SETTINGS" 2>/dev/null \
        | grep -qE '"(bash |sh )?[^"[:space:]]*(claude-octopus/statusline\.sh|hooks/octopus-statusline\.sh)'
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
    chmod +x "$tmp"
    mv -f "$tmp" "$RESOLVER_DST"
fi

: # pass-through — current hook schema treats silence as continue
exit 0
