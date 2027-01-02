#!/usr/bin/env bash
# Claude Octopus Dependency Installer
# ═══════════════════════════════════════════════════════════════════════════════
# Called by /octo:setup and Doctor diagnostics to detect and install dependencies.
# Usage: install-deps.sh [check|install|install-statusline|install-plugins]
#   check             — Report missing deps as structured output
#   install           — Install all missing deps (npm, brew, statusline, plugins)
#   install-statusline — Install just the statusline resolver
#   install-plugins   — Show plugin install commands for recommended plugins

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/.." && pwd -P)"
source "${PLUGIN_ROOT}/scripts/lib/cursor-agent.sh" 2>/dev/null || true
source "${PLUGIN_ROOT}/scripts/lib/plugin-root.sh" 2>/dev/null || true

# ── Helpers ───────────────────────────────────────────────────────────────────

has_cmd() { command -v "$1" &>/dev/null; }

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

# Stale versioned plugin cache statusLine path, for any marketplace slug.
OCTO_STALE_STATUSLINE_RE='plugins/cache/[^/"]+/octo/[^/"]+/hooks/octopus-statusline\.sh'

_octo_claude_config_dir() {
    local dir="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
    if [[ -n "${CLAUDE_CONFIG_DIR:-}" && -n "${HOME:-}" ]]; then
        case "$dir" in
            [~]) dir="$HOME" ;;
            [~]/*) dir="${HOME%/}/${dir#\~/}" ;;
        esac
    fi
    printf '%s\n' "${dir%/}"
}

node_major() {
    if has_cmd node; then
        node -e 'console.log(process.versions.node.split(".")[0])' 2>/dev/null || echo "0"
    else
        echo "0"
    fi
}

# ── Check: enumerate missing deps ────────────────────────────────────────────

check_deps() {
    local missing=()
    local warnings=()
    local ok=()

    # Node.js
    if has_cmd node; then
        local nv
        nv=$(node_major)
        if [[ "$nv" -ge 16 ]]; then
            ok+=("node:Node.js $(node --version) (Tier 1 HUD ready)")
        else
            warnings+=("node_old:Node.js v${nv} detected — Tier 1 HUD needs 16+, falling back to Tier 2")
        fi
    else
        missing+=("node:Node.js — needed for Tier 1 HUD (Tier 2/3 still work)")
    fi

    # jq (Tier 2 statusline)
    if has_cmd jq; then
        ok+=("jq:jq $(jq --version 2>/dev/null || echo 'installed')")
    else
        warnings+=("jq:jq not installed — Tier 2 statusline unavailable, using Tier 3 pure bash")
    fi

    # Codex CLI
    if has_cmd codex; then
        ok+=("codex:Codex CLI installed")
    else
        missing+=("codex:Codex CLI — npm install -g @openai/codex")
    fi

    # Antigravity CLI (Google seat)
    if has_cmd agy; then
        ok+=("agy:Antigravity CLI installed")
    else
        warnings+=("agy:Antigravity CLI not installed (optional) — install agy from Google Antigravity")
    fi

    # Ollama (optional — local LLM)
    if has_cmd ollama; then
        if curl -sf http://localhost:11434/api/tags &>/dev/null; then
            ok+=("ollama:Ollama installed and running")
        else
            warnings+=("ollama_stopped:Ollama installed but server not running — run: ollama serve")
        fi
    else
        warnings+=("ollama:Ollama not installed (optional) — brew install ollama for zero-cost local LLM")
    fi

    # GitHub Copilot CLI (optional — zero additional cost)
    if has_cmd copilot; then
        ok+=("copilot:Copilot CLI installed")
    else
        warnings+=("copilot:Copilot CLI not installed (optional) — brew install copilot-cli for zero-cost research")
    fi

    # Qwen CLI (optional — API-key / Coding-Plan auth)
    if has_cmd qwen; then
        ok+=("qwen:Qwen CLI installed")
    else
        warnings+=("qwen:Qwen CLI not installed (optional) — npm install -g @qwen-code/qwen-code; auth via QWEN_API_KEY or Coding-Plan")
    fi

    # Kimi Code CLI (optional — config.toml provider credentials or /login)
    if has_cmd kimi; then
        local kimi_version
        kimi_version="$(unset XINDU_API_KEY && kimi --version 2>/dev/null || true)"
        if [[ "$kimi_version" == "kimi, version "* ]]; then
            warnings+=("kimi_legacy:Legacy kimi-cli detected — install current Kimi Code: curl -fsSL https://code.kimi.com/kimi-code/install.sh | bash. The installer renames the old executable to kimi-legacy; first launch offers data migration, or run kimi migrate manually. OAuth is not migrated, so run kimi and enter /login again.")
        else
            ok+=("kimi:Kimi Code CLI installed")
        fi
    else
        warnings+=("kimi:Kimi Code CLI not installed (optional) — install: curl -fsSL https://code.kimi.com/kimi-code/install.sh | bash; then run kimi and enter /login")
    fi

    # Cursor CLI (optional — Cursor subscription models via the `agent` binary)
    if declare -f _is_cursor_agent_binary >/dev/null 2>&1 && _is_cursor_agent_binary; then
        ok+=("cursor-agent:Cursor Agent CLI installed")
    else
        warnings+=("cursor-agent:Cursor Agent CLI not installed (optional) — curl -fsSL https://cursor.com/install | bash")
    fi

    # RTK (optional — bash output compression)
    if has_cmd rtk; then
        local rtk_ver
        rtk_ver=$(rtk --version 2>/dev/null | head -1) || rtk_ver="unknown"
        local rtk_hook="no"
        local settings_file="${HOME}/.claude/settings.json"
        if [[ -f "$settings_file" ]] && grep -q 'rtk' "$settings_file" 2>/dev/null; then
            rtk_hook="yes"
        fi
        if declare -f octo_is_windows_git_bash >/dev/null 2>&1 && octo_is_windows_git_bash; then
            ok+=("rtk:RTK ${rtk_ver} installed; hook check skipped on Windows Git Bash (RTK uses CLAUDE.md injection mode)")
        elif [[ "$rtk_hook" == "yes" ]]; then
            ok+=("rtk:RTK ${rtk_ver} installed, hook active (bash output compression enabled)")
        else
            warnings+=("rtk:RTK ${rtk_ver} installed but Claude Code hook not configured. Run: rtk init -g")
        fi
    else
        if declare -f octo_is_windows_git_bash >/dev/null 2>&1 && octo_is_windows_git_bash; then
            warnings+=("rtk:RTK not installed (optional) — saves tokens on bash output. On Windows Git Bash, install RTK and use its CLAUDE.md injection mode instead of rtk init -g.")
        else
            warnings+=("rtk:RTK not installed (optional) — saves 60-90% tokens on bash output. Install: brew install rtk && rtk init -g. Run octopus doctor for guided setup.")
        fi
    fi

    # Statusline resolver
    local resolver="$HOME/.claude-octopus/statusline.sh"
    if [[ -f "$resolver" && -r "$resolver" ]]; then
        local resolver_bytes
        resolver_bytes="$(wc -c < "$resolver" 2>/dev/null | tr -d '[:space:]')"
        if [[ "$resolver_bytes" =~ ^[0-9]+$ ]] && (( resolver_bytes <= 262144 )) \
            && grep -Eq '^#[[:blank:]]*octopus-statusline-resolver-version:[[:blank:]]*([2-9]|[1-9][0-9]{1,14})[[:blank:]]*$' "$resolver" 2>/dev/null; then
            ok+=("statusline:Statusline resolver installed")
        else
            warnings+=("statusline:Statusline resolver is outdated - run install-deps.sh install-statusline to refresh")
        fi
    else
        missing+=("statusline:Statusline resolver — auto-updates version on plugin upgrades")
    fi

    # Statusline settings.json check
    local settings
    settings="$(_octo_claude_config_dir)/settings.json"
    if [[ -f "$settings" ]]; then
        if grep -qE "$OCTO_STALE_STATUSLINE_RE" "$settings" 2>/dev/null; then
            warnings+=("statusline_stale:settings.json has versioned statusline path — will go stale on updates")
        elif grep -q 'claude-octopus/statusline.sh' "$settings" 2>/dev/null; then
            ok+=("statusline_cfg:settings.json uses stable resolver path")
        elif grep -q 'octopus-statusline' "$settings" 2>/dev/null; then
            ok+=("statusline_cfg:Statusline configured (custom path)")
        fi
    fi

    # Recommended plugins
    local plugins_json="$HOME/.claude/settings.json"
    if [[ -f "$plugins_json" ]]; then
        if grep -q '"claude-mem@thedotmack": true' "$plugins_json" 2>/dev/null; then
            ok+=("claude-mem:claude-mem plugin installed")
        else
            missing+=("claude-mem:claude-mem plugin — persistent cross-session memory")
        fi
        if grep -q 'agentmemory' "$plugins_json" 2>/dev/null || command -v agentmemory >/dev/null 2>&1; then
            ok+=("agentmemory:agentmemory companion detected")
        else
            warnings+=("agentmemory:agentmemory companion — optional persistent cross-agent memory")
        fi
        if grep -q '"document-skills@anthropic-agent-skills": true' "$plugins_json" 2>/dev/null; then
            ok+=("document-skills:document-skills plugin installed")
        else
            warnings+=("document-skills:document-skills plugin — PDF/DOCX/PPTX/XLSX export (optional, needed for /octo:km)")
        fi
    fi
    if command -v deja >/dev/null 2>&1; then
        ok+=("deja:deja companion detected")
    fi

    # Output
    echo "=== DEPENDENCY CHECK ==="
    echo ""
    if [[ ${#ok[@]} -gt 0 ]]; then
        echo "✅ Installed:"
        for item in "${ok[@]}"; do
            echo "   ✓ ${item#*:}"
        done
    fi
    if [[ ${#warnings[@]} -gt 0 ]]; then
        echo ""
        echo "⚠️  Warnings:"
        for item in "${warnings[@]}"; do
            echo "   ⚠ ${item#*:}"
        done
    fi
    if [[ ${#missing[@]} -gt 0 ]]; then
        echo ""
        echo "❌ Missing:"
        for item in "${missing[@]}"; do
            echo "   ✗ ${item#*:}"
        done
    fi
    echo ""
    if [[ ${#missing[@]} -eq 0 && ${#warnings[@]} -eq 0 ]]; then
        echo "STATUS=healthy"
    elif [[ ${#missing[@]} -eq 0 ]]; then
        echo "STATUS=warnings"
    else
        echo "STATUS=missing_deps"
        echo "MISSING_COUNT=${#missing[@]}"
    fi
}

# ── Install: statusline resolver ──────────────────────────────────────────────

install_statusline() {
    local src="$PLUGIN_ROOT/hooks/statusline-resolver.sh"
    local dst="$HOME/.claude-octopus/statusline.sh"

    if [[ ! -f "$src" ]]; then
        echo "ERROR: statusline-resolver.sh not found in plugin" >&2
        return 1
    fi

    mkdir -p "$(dirname "$dst")"
    # Copy to a same-directory temp file and rename it into place, so a symlink or
    # hard link at $dst is replaced rather than written through.
    local tmp
    tmp="$(mktemp "$(dirname "$dst")/.statusline.sh.XXXXXX")" || return 1
    if ! cp "$src" "$tmp" || ! chmod 755 "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    # Reported here; octo_rename_exact also fails on a directory planted after this check.
    if [[ -L "$dst" || -d "$dst" ]]; then
        rm -f "$tmp"
        echo "ERROR: $dst is a symlink or directory; refusing to replace it. Remove it and re-run." >&2
        return 1
    fi
    if ! octo_rename_exact "$tmp" "$dst"; then
        rm -f "$tmp"
        echo "ERROR: could not rename the statusline resolver into $dst" >&2
        return 1
    fi
    echo "✓ Installed statusline resolver to $dst"

    # Let the JSON-safe migrator decide whether repair is needed; it is a no-op otherwise.
    local settings
    settings="$(_octo_claude_config_dir)/settings.json"
    if [[ -f "$settings" ]]; then
        if has_cmd node; then
            if ! node "$PLUGIN_ROOT/scripts/statusline-migrate.mjs" migrate --mode legacy --apply --settings="$settings"; then
                echo "⚠ Could not repair settings.json. Preview with: octopus statusline migrate --mode legacy --dry-run"
            fi
        elif grep -qE "$OCTO_STALE_STATUSLINE_RE" "$settings" 2>/dev/null; then
            echo "⚠ settings.json may have a versioned statusline path. With Node.js installed, run: octopus statusline migrate --mode legacy --apply"
        fi
    fi
}

# ── Install: show plugin install commands ─────────────────────────────────────

install_plugins() {
    local settings="$HOME/.claude/settings.json"
    local any_missing=false

    echo "=== RECOMMENDED PLUGINS ==="
    echo ""

    if [[ -f "$settings" ]] && ! grep -q '"claude-mem@thedotmack": true' "$settings" 2>/dev/null; then
        echo "📦 claude-mem — Persistent cross-session memory"
        echo "   Enables /mem-search, /make-plan, /do workflows"
        echo "   Install: /plugin install claude-mem@thedotmack"
        echo ""
        any_missing=true
    fi

    if [[ -f "$settings" ]] && ! grep -q 'agentmemory' "$settings" 2>/dev/null && ! command -v agentmemory >/dev/null 2>&1; then
        echo "📦 agentmemory — Persistent cross-agent memory (optional)"
        echo "   Enables shared memory through MCP/REST across Claude Code, Codex, Cursor, and other agents"
        echo "   Install: npm install -g @agentmemory/agentmemory && agentmemory connect claude-code"
        echo ""
        any_missing=true
    fi

    if [[ -f "$settings" ]] && ! grep -q '"document-skills@anthropic-agent-skills": true' "$settings" 2>/dev/null; then
        echo "📦 document-skills — Document export (PDF, DOCX, PPTX, XLSX)"
        echo "   Required for /octo:km Knowledge Work mode"
        echo "   Install: /plugin install document-skills@anthropic-agent-skills"
        echo ""
        any_missing=true
    fi

    if [[ "$any_missing" == "false" ]]; then
        echo "✓ All recommended plugins are installed"
    else
        echo "---"
        echo "Note: Plugin installs require the /plugin command in Claude Code."
        echo "Copy and paste the install commands above."
    fi
}

# ── Install: all missing deps ─────────────────────────────────────────────────

install_all() {
    echo "=== INSTALLING DEPENDENCIES ==="
    echo ""

    # Statusline resolver (always safe to install/update)
    install_statusline
    echo ""

    # jq
    if ! has_cmd jq; then
        if has_cmd brew; then
            echo "Installing jq via Homebrew..."
            brew install jq 2>&1 && echo "✓ jq installed" || echo "⚠ jq install failed — Tier 2 statusline unavailable"
        elif has_cmd apt-get; then
            echo "Installing jq via apt..."
            sudo apt-get install -y jq 2>&1 && echo "✓ jq installed" || echo "⚠ jq install failed"
        else
            echo "⚠ Cannot auto-install jq — install manually (brew install jq / apt install jq)"
        fi
        echo ""
    fi

    # Codex CLI
    if ! has_cmd codex; then
        if has_cmd npm; then
            echo "Installing Codex CLI..."
            npm install -g @openai/codex 2>&1 && echo "✓ Codex CLI installed" || echo "⚠ Codex install failed — try: sudo npm install -g @openai/codex"
        else
            echo "⚠ Cannot install Codex CLI — npm not found. Install Node.js first: https://nodejs.org/"
        fi
        echo ""
    fi

    # Plugins (can't auto-install — show commands)
    install_plugins
}

# ── Main ──────────────────────────────────────────────────────────────────────

case "${1:-check}" in
    check)             check_deps ;;
    install)           install_all ;;
    install-statusline) install_statusline ;;
    install-plugins)   install_plugins ;;
    *)
        echo "Usage: install-deps.sh [check|install|install-statusline|install-plugins]" >&2
        exit 1
        ;;
esac
