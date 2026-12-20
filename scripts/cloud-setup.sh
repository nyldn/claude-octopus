#!/usr/bin/env bash
# Claude Octopus — Cloud Environment Setup Script
# Ready-to-run / ready-to-paste setup for Claude Code cloud environments
# (claude.ai/code) to enable multi-LLM workflows using canonical providers
# (Codex + Antigravity/agy + optional RTK via brew/cargo).
#
# Bash 3.2 compatible; no jq required.

set -euo pipefail

MODE="setup"
WITH_RTK=false
JSON_OUTPUT=false
CODEX_NPM_SPEC="${OCTOPUS_CODEX_NPM_SPEC:-@openai/codex@0}"

SCRIPT_NAME="${0##*/}"

usage() {
    printf '%s\n' \
        "Usage: ${SCRIPT_NAME} [OPTIONS]" \
        "" \
        "Prepare a Claude Code cloud environment (claude.ai/code) for multi-LLM" \
        "Claude Octopus workflows by installing pinned Codex CLI and verifying" \
        "canonical provider CLI availability (codex, agy) and API key presence." \
        "" \
        "Options:" \
        "  -h, --help      Show this help message and exit" \
        "  --check         Read-only inspection of CLIs and environment variables" \
        "  --dry-run       Read-only inspection plus planned install actions (no changes)" \
        "  --with-rtk      Opt-in installation of the RTK token optimizer via brew or cargo" \
        "  --json          Emit machine-readable JSON status output (no jq required)" \
        "" \
        "Environment variables (configure in claude.ai/code -> environment settings):" \
        "  OPENAI_API_KEY          Required for Codex CLI (@openai/codex)" \
        "  PERPLEXITY_API_KEY      Optional: live web and CVE research (research-only)" \
        "  OPENROUTER_API_KEY      Optional: multi-model gateway fallback" \
        "  OCTOPUS_CODEX_NPM_SPEC  Optional: override pinned Codex npm spec (default: @openai/codex@0)" \
        "" \
        "Canonical Gemini provider:" \
        "  Gemini runs through the canonical \"agy\" CLI using cli-session authentication," \
        "  not the retired @google/gemini-cli npm package or raw GEMINI_API_KEY." \
        "" \
        "Network access:" \
        "  Set cloud environment network access to \"Full internet\" so npm package" \
        "  installs and external provider API calls can succeed." \
        "" \
        "Safety:" \
        "  - Read-only modes (--check, --dry-run) make zero modifications." \
        "  - Environment variable values are NEVER printed (only \"set\" or \"unset\")." \
        "  - Installer subprocesses (npm, brew, cargo) run with provider/cloud" \
        "    credentials stripped via env -u." \
        "  - Optional RTK installation is off by default, uses brew or cargo only," \
        "    and never pipes remote install scripts to a shell."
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

case "$CODEX_NPM_SPEC" in
    -*)
        printf 'Error: invalid OCTOPUS_CODEX_NPM_SPEC (must not start with "-")\n' >&2
        exit 2
        ;;
esac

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

json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    s="${s//$'\n'/\\n}"
    s="${s//$'\r'/\\r}"
    s="${s//$'\t'/\\t}"
    printf '%s' "$s"
}

# Report strictly "set" or "unset" — never read/echo the secret value to output.
env_status() {
    local var_name="$1"
    local val=""
    case "$var_name" in
        OPENAI_API_KEY)     val="${OPENAI_API_KEY:-}" ;;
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

# Strip provider and cloud credentials before invoking package installers.
run_installer_sanitized() {
    if has_cmd env; then
        env \
            -u OPENAI_API_KEY \
            -u GEMINI_API_KEY \
            -u GOOGLE_API_KEY \
            -u ANTHROPIC_API_KEY \
            -u PERPLEXITY_API_KEY \
            -u OPENROUTER_API_KEY \
            -u GITHUB_TOKEN \
            -u GH_TOKEN \
            "$@"
    elif [[ -x /usr/bin/env ]]; then
        /usr/bin/env \
            -u OPENAI_API_KEY \
            -u GEMINI_API_KEY \
            -u GOOGLE_API_KEY \
            -u ANTHROPIC_API_KEY \
            -u PERPLEXITY_API_KEY \
            -u OPENROUTER_API_KEY \
            -u GITHUB_TOKEN \
            -u GH_TOKEN \
            "$@"
    else
        (
            unset OPENAI_API_KEY GEMINI_API_KEY GOOGLE_API_KEY \
                ANTHROPIC_API_KEY PERPLEXITY_API_KEY OPENROUTER_API_KEY \
                GITHUB_TOKEN GH_TOKEN
            "$@"
        )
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

    log_info "  [install] npm install -g ${pkg_name} (credentials stripped) ..."
    if run_installer_sanitized npm install -g "$pkg_name" >/dev/null 2>&1; then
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
        log_info "  [install] brew install rtk (credentials stripped) ..."
        if run_installer_sanitized brew install rtk >/dev/null 2>&1; then
            log_info "  [ok] installed rtk via Homebrew"
            return 0
        fi
        log_info "  [warn] brew install rtk failed (continuing)"
    fi

    if has_cmd cargo; then
        log_info "  [install] cargo install rtk (credentials stripped) ..."
        if run_installer_sanitized cargo install rtk >/dev/null 2>&1; then
            log_info "  [ok] installed rtk via Cargo"
            return 0
        fi
        log_info "  [warn] cargo install rtk failed (continuing)"
    fi

    log_info "  [warn] brew and cargo could not install rtk; install manually with:"
    log_info "         brew install rtk"
    log_info "         cargo install rtk"
    return 0
}

run_setup() {
    log_info "Claude Octopus Cloud Setup"
    log_info "=========================="
    install_npm_cli "codex" "$CODEX_NPM_SPEC" || true

    if has_cmd agy; then
        log_info "  [ok] agy CLI present (canonical Gemini provider; cli-session auth)"
    else
        log_info "  [info] agy CLI missing (Gemini uses canonical agy cli-session auth, not retired @google/gemini-cli)"
    fi

    if [[ "$WITH_RTK" == "true" ]]; then
        install_rtk_opt_in || true
    fi
    log_info ""
}

render_report() {
    local codex_st agy_st rtk_st node_st npm_st
    local openai_env perplexity_env openrouter_env
    local codex_ready="false" agy_ready="false" perplexity_ready="false" openrouter_ready="false"
    local multi_llm_ready="false"
    local escaped_spec=""

    codex_st="$(cli_status codex)"
    agy_st="$(cli_status agy)"
    rtk_st="$(cli_status rtk)"
    node_st="$(cli_status node)"
    npm_st="$(cli_status npm)"

    openai_env="$(env_status OPENAI_API_KEY)"
    perplexity_env="$(env_status PERPLEXITY_API_KEY)"
    openrouter_env="$(env_status OPENROUTER_API_KEY)"

    if [[ "$codex_st" == "present" && "$openai_env" == "set" ]]; then
        codex_ready="true"
    fi
    if [[ "$agy_st" == "present" ]]; then
        agy_ready="true"
    fi
    if [[ "$perplexity_env" == "set" ]]; then
        perplexity_ready="true"
    fi
    if [[ "$openrouter_env" == "set" ]]; then
        openrouter_ready="true"
    fi
    # Multi-LLM execution requires at least one canonical non-Claude execution
    # provider: (codex CLI + OPENAI_API_KEY) OR (canonical agy CLI).
    # Bare legacy gemini binaries, PERPLEXITY_API_KEY alone, or
    # OPENROUTER_API_KEY alone never satisfy multi_llm_ready.
    if [[ "$codex_ready" == "true" || "$agy_ready" == "true" ]]; then
        multi_llm_ready="true"
    fi

    if [[ "$JSON_OUTPUT" == "true" ]]; then
        escaped_spec="$(json_escape "$CODEX_NPM_SPEC")"
        printf '{\n'
        printf '  "schema": "octopus/cloud-setup-v1",\n'
        printf '  "mode": "%s",\n' "$MODE"
        printf '  "with_rtk": %s,\n' "$WITH_RTK"
        printf '  "codex_npm_spec": "%s",\n' "$escaped_spec"
        printf '  "clis": {\n'
        printf '    "codex": "%s",\n' "$codex_st"
        printf '    "agy": "%s",\n' "$agy_st"
        printf '    "rtk": "%s",\n' "$rtk_st"
        printf '    "node": "%s",\n' "$node_st"
        printf '    "npm": "%s"\n' "$npm_st"
        printf '  },\n'
        printf '  "env": {\n'
        printf '    "OPENAI_API_KEY": "%s",\n' "$openai_env"
        printf '    "PERPLEXITY_API_KEY": "%s",\n' "$perplexity_env"
        printf '    "OPENROUTER_API_KEY": "%s"\n' "$openrouter_env"
        printf '  },\n'
        printf '  "ready_providers": {\n'
        printf '    "codex": %s,\n' "$codex_ready"
        printf '    "agy": %s,\n' "$agy_ready"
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
    printf '  %-10s %s\n' "agy:" "${agy_st} (canonical Gemini CLI; cli-session auth)"
    printf '  %-10s %s\n' "rtk:" "${rtk_st} (optional)"
    printf '  %-10s %s\n' "node:" "$node_st"
    printf '  %-10s %s\n' "npm:" "$npm_st"
    printf '\n'
    printf 'Environment variables (values redacted):\n'
    printf '  %-20s %s\n' "OPENAI_API_KEY:" "$openai_env"
    printf '  %-20s %s\n' "PERPLEXITY_API_KEY:" "${perplexity_env} (optional; research-only)"
    printf '  %-20s %s\n' "OPENROUTER_API_KEY:" "${openrouter_env} (optional; gateway fallback)"
    printf '\n'
    printf 'Note: Gemini runs through canonical agy CLI session auth, not retired @google/gemini-cli or raw GEMINI_API_KEY.\n'

    if [[ "$MODE" == "dry-run" ]]; then
        printf '\n'
        printf 'Planned actions (dry-run — no changes made):\n'
        if [[ "$codex_st" == "missing" ]]; then
            printf '  - Install Codex CLI: npm install -g %s (credentials stripped via env -u)\n' "$CODEX_NPM_SPEC"
        else
            printf '  - Skip Codex CLI (already present)\n'
        fi
        if [[ "$agy_st" == "present" ]]; then
            printf '  - Canonical Gemini CLI (agy): already present (cli-session auth)\n'
        else
            printf '  - Canonical Gemini CLI (agy): not installed via npm (requires agy cli-session auth)\n'
        fi
        if [[ "$WITH_RTK" == "true" ]]; then
            if [[ "$rtk_st" == "missing" ]]; then
                printf '  - Install RTK (opt-in --with-rtk enabled; brew install rtk or cargo install rtk only, credentials stripped)\n'
            else
                printf '  - Skip RTK (already present)\n'
            fi
        else
            printf '  - Skip RTK (opt-in only; pass --with-rtk to install via brew or cargo)\n'
        fi
    fi

    printf '\n'
    if [[ "$multi_llm_ready" == "true" ]]; then
        printf 'Status: multi-LLM cloud environment ready.\n'
    else
        printf 'Status: Claude-only mode (install Codex CLI + set OPENAI_API_KEY, or provision canonical agy CLI, for multi-LLM execution).\n'
    fi
}

if [[ "$MODE" == "setup" ]]; then
    run_setup
fi

render_report
