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


RESOLVER_SRC="${CLAUDE_PLUGIN_ROOT}/hooks/statusline-resolver.sh"
RESOLVER_DST="$HOME/.claude-octopus/statusline.sh"
SETTINGS="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json"

# Do not install or configure a statusline merely because Octopus is present.
# Refresh only an existing Octopus statusline installation or settings entry.
has_existing_octopus_statusline=false
[[ -f "$RESOLVER_DST" ]] && has_existing_octopus_statusline=true
if [[ -f "$SETTINGS" ]] && grep -qE 'claude-octopus/statusline\.sh|plugins/cache/[^/"]+/octo/[^/"]+/hooks/octopus-statusline\.sh' "$SETTINGS" 2>/dev/null; then
    has_existing_octopus_statusline=true
fi
[[ "$has_existing_octopus_statusline" == "true" ]] || exit 0

# ── Install/update the resolver if missing or outdated ───────────────────────
if [[ -f "$RESOLVER_SRC" ]]; then
    needs_update=false
    if [[ ! -f "$RESOLVER_DST" ]]; then
        needs_update=true
    elif ! diff -q "$RESOLVER_SRC" "$RESOLVER_DST" &>/dev/null; then
        needs_update=true
    fi
    if [[ "$needs_update" == "true" ]]; then
        mkdir -p "$(dirname "$RESOLVER_DST")"
        cp "$RESOLVER_SRC" "$RESOLVER_DST"
        chmod +x "$RESOLVER_DST"
    fi
fi

: # pass-through — current hook schema treats silence as continue
exit 0
