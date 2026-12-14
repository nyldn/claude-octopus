#!/usr/bin/env bash
# Claude Octopus Statusline Resolver - version-agnostic launcher
# octopus-statusline-resolver-version: 2
# ═══════════════════════════════════════════════════════════════════════════════
# Installed to ~/.claude-octopus/statusline.sh by the plugin.
# settings.json points here so the statusline survives plugin updates.
# Finds the latest cached plugin version and delegates to octopus-statusline.sh.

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

_octo_find_statusline_in_base() {
    local base="$1" ver="" found=""
    [[ -d "$base" ]] || return 1
    while IFS= read -r ver; do
        if [[ -n "$ver" && -f "$base/$ver/hooks/octopus-statusline.sh" && -r "$base/$ver/hooks/octopus-statusline.sh" ]]; then
            found="$base/$ver/hooks/octopus-statusline.sh"
        fi
    done < <(ls -1 "$base" 2>/dev/null | { sort -V 2>/dev/null || sort; })
    [[ -n "$found" ]] || return 1
    printf '%s\n' "$found"
}

_octo_find_statusline_in_cache() {
    local cache_dir="$1" slug_octo=""
    [[ -d "$cache_dir" ]] || return 1
    if _octo_find_statusline_in_base "$cache_dir/nyldn-plugins/octo"; then
        return 0
    fi
    for slug_octo in "$cache_dir"/*/octo; do
        [[ "$slug_octo" == "$cache_dir/nyldn-plugins/octo" ]] && continue
        if _octo_find_statusline_in_base "$slug_octo"; then
            return 0
        fi
    done
    return 1
}

TARGET=""
if [[ -n "${CLAUDE_CONFIG_DIR:-}" ]]; then
    _octo_cfg="$(_octo_expand_home "$CLAUDE_CONFIG_DIR")"
    TARGET="$(_octo_find_statusline_in_cache "${_octo_cfg%/}/plugins/cache" || true)"
fi
if [[ -z "$TARGET" && -n "${HOME:-}" ]]; then
    TARGET="$(_octo_find_statusline_in_cache "${HOME%/}/.claude/plugins/cache" || true)"
fi
[[ -n "$TARGET" ]] || exit 0
exec bash "$TARGET" ${1+"$@"}
