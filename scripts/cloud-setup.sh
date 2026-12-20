#!/usr/bin/env bash
# Claude Octopus — Cloud Environment Setup Script
# Ready-to-run / ready-to-paste setup for Claude Code cloud environments
# (claude.ai/code) to enable multi-LLM workflows (Codex + Gemini + optional RTK).
#
# Bash 3.2 compatible; no jq required.

set -euo pipefail

MODE="setup"
WITH_RTK=false
JSON_OUTPUT=false

SCRIPT_NAME="${0##*/}"

usage() {
    printf '%s\n' \
        "Usage: ${SCRIPT_NAME} [OPTIONS]" \
        "" \
        "Prepare a Claude Code cloud environment (claude.ai/code) for multi-LLM" \
        "Claude Octopus workflows by installing Codex CLI and Gemini CLI, then" \
        "verifying CLI availability and API key presence." \
        "" \
        "Options:" \
        "  -h, --help      Show this help message and exit" \
        "  --check         Read-only inspection of CLIs and environment variables" \
        "  --dry-run       Read-only inspection plus planned install actions (no changes)" \
        "  --with-rtk      Opt-in installation of the RTK token optimizer (off by default)" \
        "  --json          Emit machine-readable JSON status output (no jq required)" \
        "" \
        "Environment variables (configure in claude.ai/code -> environment settings):" \
        "  OPENAI_API_KEY       Required for Codex CLI (@openai/codex)" \
        "  GEMINI_API_KEY       Required for Gemini CLI (@google/gemini-cli)" \
        "  PERPLEXITY_API_KEY   Optional: live web and CVE research" \
        "  OPENROUTER_API_KEY   Optional: multi-model gateway fallback" \
        "" \
        "Network access:" \
        "  Set cloud environment network access to \"Full internet\" so npm package" \
        "  installs and external provider API calls can succeed." \
        "" \
        "Safety:" \
        "  - Read-only modes (--check, --dry-run) make zero modifications." \
        "  - Environment variable values are NEVER printed (only \"set\" or \"unset\")." \
        "  - Remote RTK installation is disabled unless --with-rtk is explicitly passed."
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --check)
            MODE="check"
            ;;
        --dry-run)
            MODE="dry-run"
            ;;
        --with-rtk)
            WITH_RTK=true
            ;;
        --json)
            JSON_OUTPUT=true
            ;;
        *)
            printf 'Error: unknown option: %s\n' "$1" >&2
            printf 'Run "%s --help" for usage.\n' "$SCRIPT_NAME" >&2
            exit 2
            ;;
    esac
    shift
done

has_cmd() {
    command -v "$1" >/dev/null 2>&1
}

cli_status() {
    if has_cmd "$1"; then
        printf 'present'
    else
        printf 'missing'
    fi
}

# Report strictly "set" or "unset" — never read/echo the secret value to output.
env_status() {
    local var_name="$1"
    local val=""
    case "$var_name" in
        OPENAI_API_KEY)     val="${OPENAI_API_KEY:-}" ;;
        GEMINI_API_KEY)     val="${GEMINI_API_KEY:-}" ;;
        PERPLEXITY_API_KEY) val="${PERPLEXITY_API_KEY:-}" ;;
        OPENROUTER_API_KEY) val="${OPENROUTER_API_KEY:-}" ;;
        *)                  val="" ;;
    esac
    if [[ -n "$val" ]]; then
        printf 'set'
    else
        printf 'unset'
    fi
}

log_info() {
    if [[ "$JSON_OUTPUT" == "true" ]]; then
        printf '%s\n' "$1" >&2
    else
        printf '%s\n' "$1"
    fi
}

install_npm_cli() {
    local bin_name="$1"
    local pkg_name="$2"

    if has_cmd "$bin_name"; then
        log_info "  [ok] ${bin_name} already installed"
        return 0
    fi

    if ! has_cmd npm; then
        log_info "  [warn] npm not found; skipping ${pkg_name} install (continuing)"
        return 0
    fi

    log_info "  [install] npm install -g ${pkg_name} ..."
    if npm install -g "$pkg_name" >/dev/null 2>&1; then
        log_info "  [ok] installed ${pkg_name}"
    else
        log_info "  [warn] failed to install ${pkg_name} (offline or permission issue; continuing)"
    fi
    return 0
}

install_rtk_opt_in() {
    if has_cmd rtk; then
        log_info "  [ok] rtk already installed"
        return 0
    fi

    if has_cmd brew; then
        log_info "  [install] brew install rtk ..."
        if brew install rtk >/dev/null 2>&1; then
            log_info "  [ok] installed rtk via Homebrew"
            return 0
        fi
    fi

    if has_cmd cargo; then
        log_info "  [install] cargo install rtk-token-killer ..."
        if cargo install rtk-token-killer >/dev/null 2>&1; then
            log_info "  [ok] installed rtk via Cargo"
            return 0
        fi
    fi

    if has_cmd curl; then
        log_info "  [install] installing rtk via opt-in remote installer ..."
        if curl -fsSL https://rtk.sh/install.sh 2>/dev/null | bash >/dev/null 2>&1; then
            log_info "  [ok] installed rtk"
        else
            log_info "  [warn] failed to install rtk (continuing)"
        fi
        return 0
    fi

    log_info "  [warn] brew, cargo, and curl not found; skipping rtk install (continuing)"
    return 0
}

run_setup() {
    log_info "Claude Octopus Cloud Setup"
    log_info "=========================="
    install_npm_cli "codex" "@openai/codex" || true
    install_npm_cli "gemini" "@google/gemini-cli" || true

    if [[ "$WITH_RTK" == "true" ]]; then
        install_rtk_opt_in || true
    fi
    log_info ""
}

render_report() {
    local codex_st gemini_st rtk_st node_st npm_st
    local openai_env gemini_env perplexity_env openrouter_env
    local codex_ready="false" gemini_ready="false" perplexity_ready="false" openrouter_ready="false"
    local multi_llm_ready="false"

    codex_st="$(cli_status codex)"
    gemini_st="$(cli_status gemini)"
    rtk_st="$(cli_status rtk)"
    node_st="$(cli_status node)"
    npm_st="$(cli_status npm)"

    openai_env="$(env_status OPENAI_API_KEY)"
    gemini_env="$(env_status GEMINI_API_KEY)"
    perplexity_env="$(env_status PERPLEXITY_API_KEY)"
    openrouter_env="$(env_status OPENROUTER_API_KEY)"

    if [[ "$codex_st" == "present" && "$openai_env" == "set" ]]; then
        codex_ready="true"
    fi
    if [[ "$gemini_st" == "present" && "$gemini_env" == "set" ]]; then
        gemini_ready="true"
    fi
    if [[ "$perplexity_env" == "set" ]]; then
        perplexity_ready="true"
    fi
    if [[ "$openrouter_env" == "set" ]]; then
        openrouter_ready="true"
    fi
    if [[ "$codex_ready" == "true" || "$gemini_ready" == "true" || "$perplexity_ready" == "true" || "$openrouter_ready" == "true" ]]; then
        multi_llm_ready="true"
    fi

    if [[ "$JSON_OUTPUT" == "true" ]]; then
        printf '{\n'
        printf '  "schema": "octopus/cloud-setup-v1",\n'
        printf '  "mode": "%s",\n' "$MODE"
        printf '  "with_rtk": %s,\n' "$WITH_RTK"
        printf '  "clis": {\n'
        printf '    "codex": "%s",\n' "$codex_st"
        printf '    "gemini": "%s",\n' "$gemini_st"
        printf '    "rtk": "%s",\n' "$rtk_st"
        printf '    "node": "%s",\n' "$node_st"
        printf '    "npm": "%s"\n' "$npm_st"
        printf '  },\n'
        printf '  "env": {\n'
        printf '    "OPENAI_API_KEY": "%s",\n' "$openai_env"
        printf '    "GEMINI_API_KEY": "%s",\n' "$gemini_env"
        printf '    "PERPLEXITY_API_KEY": "%s",\n' "$perplexity_env"
        printf '    "OPENROUTER_API_KEY": "%s"\n' "$openrouter_env"
        printf '  },\n'
        printf '  "ready_providers": {\n'
        printf '    "codex": %s,\n' "$codex_ready"
        printf '    "gemini": %s,\n' "$gemini_ready"
        printf '    "perplexity": %s,\n' "$perplexity_ready"
        printf '    "openrouter": %s\n' "$openrouter_ready"
        printf '  },\n'
        printf '  "multi_llm_ready": %s\n' "$multi_llm_ready"
        printf '}\n'
        return 0
    fi

    case "$MODE" in
        check)   printf 'Claude Octopus Cloud Environment Check (read-only)\n' ;;
        dry-run) printf 'Claude Octopus Cloud Environment Dry-Run (read-only)\n' ;;
        *)       printf 'Claude Octopus Cloud Setup Verification\n' ;;
    esac
    printf '%s\n' '----------------------------------------'
    printf 'CLIs:\n'
    printf '  %-10s %s\n' "codex:" "$codex_st"
    printf '  %-10s %s\n' "gemini:" "$gemini_st"
    printf '  %-10s %s\n' "rtk:" "${rtk_st} (optional)"
    printf '  %-10s %s\n' "node:" "$node_st"
    printf '  %-10s %s\n' "npm:" "$npm_st"
    printf '\n'
    printf 'Environment variables (values redacted):\n'
    printf '  %-20s %s\n' "OPENAI_API_KEY:" "$openai_env"
    printf '  %-20s %s\n' "GEMINI_API_KEY:" "$gemini_env"
    printf '  %-20s %s\n' "PERPLEXITY_API_KEY:" "$perplexity_env"
    printf '  %-20s %s\n' "OPENROUTER_API_KEY:" "$openrouter_env"

    if [[ "$MODE" == "dry-run" ]]; then
        printf '\n'
        printf 'Planned actions (dry-run — no changes made):\n'
        if [[ "$codex_st" == "missing" ]]; then
            printf '  - Install Codex CLI: npm install -g @openai/codex\n'
        else
            printf '  - Skip Codex CLI (already present)\n'
        fi
        if [[ "$gemini_st" == "missing" ]]; then
            printf '  - Install Gemini CLI: npm install -g @google/gemini-cli\n'
        else
            printf '  - Skip Gemini CLI (already present)\n'
        fi
        if [[ "$WITH_RTK" == "true" ]]; then
            if [[ "$rtk_st" == "missing" ]]; then
                printf '  - Install RTK (opt-in --with-rtk enabled)\n'
            else
                printf '  - Skip RTK (already present)\n'
            fi
        else
            printf '  - Skip RTK (opt-in only; pass --with-rtk to install)\n'
        fi
    fi

    printf '\n'
    if [[ "$multi_llm_ready" == "true" ]]; then
        printf 'Status: multi-LLM cloud environment ready.\n'
    else
        printf 'Status: Claude-only mode (install Codex/Gemini CLIs and set API keys for multi-LLM consensus).\n'
    fi
}

if [[ "$MODE" == "setup" ]]; then
    run_setup
fi

render_report
