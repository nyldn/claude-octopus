#!/usr/bin/env bash
# Host runtime detection shared by orchestrate.sh, lifecycle.sh and
# plugin-update.sh. Source-safe: no main execution block.
#
# Runtime markers outrank configuration hints. Codex injects CODEX_THREAD_ID,
# CODEX_SESSION_ID and CODEX_VERSION into every command it runs (and
# CODEX_SANDBOX under the macOS sandbox), and it also supplies
# CLAUDE_PLUGIN_ROOT to plugin hooks, so Codex markers are checked first.
# CODEX_HOME only names a config directory and is often exported globally, so
# it is the last hint, after Claude Code's own runtime markers: treating it as
# a runtime marker made Claude Code sessions look like Codex hosts, which marked
# codex council seats host-native.

# True when a path is inside a Codex plugin cache (default or CODEX_HOME).
_octo_is_codex_plugin_cache() {
    local root="${1:-}" codex_home="${CODEX_HOME:-}"
    [[ -n "$root" ]] || return 1
    [[ "$root" == *"/.codex/plugins/cache/"* ]] && return 0
    codex_home="${codex_home%/}"
    [[ -n "$codex_home" && "$root" == "$codex_home/plugins/cache/"* ]]
}

# Print factory, codex, claude or standalone.
octo_detect_host_runtime() {
    local plugin_root="${1:-}"

    if [[ -n "${DROID_PLUGIN_ROOT:-}" ]]; then
        printf 'factory\n'
    elif [[ -n "${CODEX_THREAD_ID:-}" || -n "${CODEX_SESSION_ID:-}" || \
            -n "${CODEX_SANDBOX:-}" || -n "${CODEX_PLUGIN_ROOT:-}" ]]; then
        printf 'codex\n'
    elif _octo_is_codex_plugin_cache "${CLAUDE_PLUGIN_ROOT:-}"; then
        # Codex supplies CLAUDE_PLUGIN_ROOT to plugin hooks; a root inside a
        # Codex plugin cache still means Codex (same rule as safety-contract.py).
        printf 'codex\n'
    elif [[ -n "${CLAUDE_PLUGIN_ROOT:-}" ]]; then
        printf 'claude\n'
    elif [[ -n "${CLAUDECODE:-}" || -n "${CLAUDE_CODE_ENTRYPOINT:-}" || \
            -n "${CLAUDE_CODE_SESSION_ID:-}" ]]; then
        # Claude Code's Bash tool sets these but not CLAUDE_PLUGIN_ROOT, so a
        # shared plugin pointing into a Codex cache still identifies Claude Code.
        printf 'claude\n'
    elif [[ "$plugin_root" == *"/.codex/"* ]]; then
        printf 'codex\n'
    elif [[ "$plugin_root" == *"/.claude/"* ]]; then
        printf 'claude\n'
    elif [[ -n "${CODEX_HOME:-}" ]]; then
        printf 'codex\n'
    else
        printf 'standalone\n'
    fi
}

# Normalize a host name or alias to a canonical config/adapters.json adapter id.
# Prints the canonical id and returns 0 on success, or returns 1 if unknown.
octo_normalize_host_id() {
    local raw="${1:-}" lowered="" _ws=$' \t\r\n\f\v'
    raw="${raw#"${raw%%[!$_ws]*}"}"
    raw="${raw%"${raw##*[!$_ws]}"}"
    [[ -n "$raw" ]] || return 1
    lowered="$(LC_ALL=C printf '%s' "$raw" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr '_' '-')"
    case "$lowered" in
        claude|claude-code) printf 'claude-code\n' ;;
        codex|codex-cli) printf 'codex\n' ;;
        cursor) printf 'cursor\n' ;;
        factory|factory-droid|droid) printf 'factory\n' ;;
        opencode|kilo|opencode-kilo) printf 'opencode\n' ;;
        copilot|copilot-cli|github-copilot|github-copilot-cli) printf 'copilot-cli\n' ;;
        gemini|gemini-cli) printf 'gemini-cli\n' ;;
        qwen|qwen-code) printf 'qwen-code\n' ;;
        devin) printf 'devin\n' ;;
        pi|omp|pi-omp) printf 'pi\n' ;;
        windsurf) printf 'windsurf\n' ;;
        cline) printf 'cline\n' ;;
        antigravity|agy) printf 'antigravity\n' ;;
        goose) printf 'goose\n' ;;
        kiro) printf 'kiro\n' ;;
        zed) printf 'zed\n' ;;
        amp) printf 'amp\n' ;;
        junie) printf 'junie\n' ;;
        jules) printf 'jules\n' ;;
        *) return 1 ;;
    esac
}

# Detect the active host as a canonical adapter id (or standalone).
# Checks active runtime markers before weak config/path hints (such as CODEX_HOME)
# while keeping octo_detect_host_runtime untouched for legacy callers.
octo_detect_adapter_host() {
    local plugin_root="${1:-}" base="" norm=""
    if [[ -n "${OCTOPUS_ADAPTER_HOST:-}" ]]; then
        if norm="$(octo_normalize_host_id "$OCTOPUS_ADAPTER_HOST")"; then
            printf '%s\n' "$norm"
            return 0
        fi
    fi

    # 1. Strong active runtime markers (same precedence as octo_detect_host_runtime,
    #    ahead of weak path and CODEX_HOME configuration hints).
    if [[ -n "${DROID_PLUGIN_ROOT:-}" ]]; then
        printf 'factory\n'
        return 0
    elif [[ -n "${CODEX_THREAD_ID:-}" || -n "${CODEX_SESSION_ID:-}" || \
            -n "${CODEX_SANDBOX:-}" || -n "${CODEX_PLUGIN_ROOT:-}" ]] || \
         _octo_is_codex_plugin_cache "${CLAUDE_PLUGIN_ROOT:-}"; then
        printf 'codex\n'
        return 0
    elif [[ -n "${CLAUDE_PLUGIN_ROOT:-}" || -n "${CLAUDECODE:-}" || \
            -n "${CLAUDE_CODE_ENTRYPOINT:-}" || -n "${CLAUDE_CODE_SESSION_ID:-}" ]]; then
        printf 'claude-code\n'
        return 0
    elif [[ -n "${CURSOR_PLUGIN_ROOT:-}" || -n "${CURSOR_TRACE_ID:-}" ]]; then
        printf 'cursor\n'
        return 0
    elif [[ -n "${OPENCODE:-}" ]]; then
        printf 'opencode\n'
        return 0
    elif [[ -n "${COPILOT_CLI:-}" ]]; then
        printf 'copilot-cli\n'
        return 0
    elif [[ -n "${GEMINI_CLI:-}" ]]; then
        printf 'gemini-cli\n'
        return 0
    elif [[ -n "${QWEN_CODE:-}" ]]; then
        printf 'qwen-code\n'
        return 0
    elif [[ -n "${WINDSURF_SESSION:-}" ]]; then
        printf 'windsurf\n'
        return 0
    elif [[ -n "${ANTIGRAVITY_AGENT:-}" ]]; then
        printf 'antigravity\n'
        return 0
    elif [[ -n "${GOOSE_SESSION_ID:-}" ]]; then
        printf 'goose\n'
        return 0
    elif [[ -n "${AMP_THREAD_ID:-}" ]]; then
        printf 'amp\n'
        return 0
    elif [[ -n "${ZED_TERM:-}" ]]; then
        printf 'zed\n'
        return 0
    fi

    # 2. Weak installation-path and CODEX_HOME hints via the legacy detector.
    base="$(octo_detect_host_runtime "$plugin_root")"
    case "$base" in
        claude) printf 'claude-code\n' ;;
        codex|factory) printf '%s\n' "$base" ;;
        *) printf 'standalone\n' ;;
    esac
}

_octo_valid_plugin_root_dir() {
    local dir="${1:-}"
    [[ -n "$dir" && -d "$dir" ]] || return 1
    [[ -f "$dir/config/adapters.json" || -f "$dir/scripts/orchestrate.sh" ]]
}

# Print the canonical physical path of the Octopus plugin root.
# Precedence: OCTOPUS_PLUGIN_ROOT override > caller hint > CLAUDE_PLUGIN_ROOT >
# this library's ancestor root > ~/.claude-octopus/plugin.
octo_resolve_plugin_root() {
    local hint="${1:-}" cand="" resolved="" self_root=""
    self_root="$(CDPATH='' cd -P -- "$(dirname "${BASH_SOURCE[0]}")/../.." 2>/dev/null && pwd -P || true)"
    for cand in \
        "${OCTOPUS_PLUGIN_ROOT:-}" \
        "$hint" \
        "${CLAUDE_PLUGIN_ROOT:-}" \
        "$self_root" \
        "${HOME:-}/.claude-octopus/plugin"
    do
        if _octo_valid_plugin_root_dir "$cand"; then
            resolved="$(CDPATH='' cd -P -- "$cand" 2>/dev/null && pwd -P || true)"
            if [[ -n "$resolved" ]]; then
                printf '%s\n' "${resolved%/}"
                return 0
            fi
        fi
    done
    return 1
}
